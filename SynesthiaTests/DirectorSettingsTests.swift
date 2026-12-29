import Foundation
import Testing

@testable import Synesthia

/// What the first launch of 2.0 makes of what 1.4 has left behind, and what stays from then on.
@MainActor
struct DirectorSettingsTests {
    /// What is stored, and what the command line says on top of it. The real argument domain belongs to the whole
    /// process, so a test can't put anything there.
    private nonisolated final class Store: OwnDefaults, @unchecked Sendable {
        let domain = "What is stored"
        /// Strings, as whoever types them has them.
        var arguments: [String: String] = [:]

        init(_ stored: [String: Any?]) { super.init(stored.compactMapValues(\.self)) }

        override func object(forKey key: String) -> Any? { arguments[key] ?? super.object(forKey: key) }
        override func bool(forKey key: String) -> Bool {
            arguments[key].map { $0 == "YES" } ?? super.bool(forKey: key)
        }
        override func volatileDomain(forName name: String) -> [String: Any] {
            name == UserDefaults.argumentDomain ? arguments : super.volatileDomain(forName: name)
        }
        override func persistentDomain(forName name: String) -> [String: Any]? {
            name == domain ? stored : nil
        }
        func written(_ key: String) -> Any? { stored[key] }
    }

    private func launch(_ store: Store) -> DirectorSettings {
        DirectorSettings(defaults: store, domain: store.domain)
    }

    // MARK: - The first launch

    /// Whoever had turned the Automatic Switch on or off keeps it that way. Whoever has used the app and never touched
    /// it had it off. A new user gets the Director.
    @Test(
        arguments: [
            (seen: true, was: nil, isOn: false), (true, true, true), (true, false, false), (nil, nil, true),
            // Quit before the welcome sheet was answered.
            (nil, false, false), (false, nil, true),
        ] as [(seen: Bool?, was: Bool?, isOn: Bool)])
    func theFirstLaunchDecides(seen: Bool?, was: Bool?, isOn: Bool) {
        let store = Store(["hasSeenWelcome": seen, "automaticSwitch": was])
        #expect(launch(store).isOn == isOn)
        #expect(store.written("director") as? Bool == isOn, "it has to be written down")

        // By the second launch everybody has seen the welcome sheet, and that says nothing any more.
        store.set(true, forKey: "hasSeenWelcome")
        #expect(launch(store).isOn == isOn)
        // Neither does a 1.4 that somebody has gone back to for a while.
        store.set(!isOn, forKey: "automaticSwitch")
        #expect(launch(store).isOn == isOn)
    }

    /// What it left out is hidden, and stays that way until somebody changes it.
    @Test func whatWasLeftOutIsHidden() {
        let store = Store([
            "hasSeenWelcome": true, "automaticSwitch": true, "automaticSwitchExcluded": ["bars", "gone"],
        ])
        let first = launch(store)
        #expect(first.hidden == ["bars", "gone"] && first.favorites.isEmpty)
        first.setHidden("bars", false)
        first.setHidden("aurora", true)
        first.setFavorite("nebula", true)
        first.isOn = false

        let second = launch(store)
        #expect(second.hidden == ["aurora", "gone"] && second.favorites == ["nebula"] && !second.isOn)
        second.setHidden("aurora", false)
        second.setHidden("gone", false)
        second.setFavorite("nebula", false)
        let third = launch(store)
        #expect(third.hidden.isEmpty && third.favorites.isEmpty)
    }

    /// `make screenshots` starts the app like this. It is off for as long as that runs, and what the first launch
    /// decides has nothing to do with it.
    @Test(arguments: [(true, false), (false, true)])
    func theCommandLineDecidesNothing(isUpdate: Bool, isOn: Bool) {
        let store = Store(isUpdate ? ["hasSeenWelcome": true] : [:])
        store.arguments = [
            "hasSeenWelcome": isUpdate ? "NO" : "YES", "automaticSwitch": isUpdate ? "YES" : "NO",
            "director": "NO",
        ]
        #expect(!launch(store).isOn)
        #expect(store.written("director") as? Bool == isOn)
        store.arguments = [:]
        #expect(launch(store).isOn == isOn)
        store.arguments = ["director": "YES"]
        #expect(launch(store).isOn)
        #expect(store.written("director") as? Bool == isOn)
    }

    // MARK: - Who overrules it

    /// Whoever picks one by hand keeps it, also after the next launch. What the Director brings on is nobody's pick.
    @Test func aPickByHandTurnsItOff() {
        let store = Store([:])
        // A tap that nothing comes out of, because the real one would ask for a permission.
        func launchApp() -> AppState {
            AppState(
                defaults: store,
                systemCapture: { scope, intake in
                    SystemAudioTap(
                        intake: intake, scope: scope, openTap: { _, _ in throw CancellationError() })
                })
        }
        let app = launchApp()
        #expect(app.director.isOn)
        app.directVisualizer("tunnel")
        #expect(app.visualizerID == "tunnel" && app.director.isOn)
        #expect(launchApp().visualizerID == "nebula")

        app.chooseVisualizer("bars")
        #expect(app.visualizerID == "bars" && !app.director.isOn)
        let next = launchApp()
        #expect(next.visualizerID == "bars" && !next.director.isOn)
        next.director.isOn = true
        #expect(next.visualizerID == "bars" && launchApp().director.isOn)
    }

    /// With Reduce Motion nothing changes by itself. Afterward the setting is what it was.
    @Test(arguments: [true, false])
    func reduceMotionWinsOverTheSetting(isOn: Bool) {
        let store = Store(["director": isOn])
        let settings = launch(store)
        #expect(!settings.directs(reduceMotion: true) && settings.directs(reduceMotion: false) == isOn)
        #expect(settings.isOn == isOn && store.written("director") as? Bool == isOn)
    }

    // MARK: - Who is on at the start (`hidden-opens-at-launch`)

    private static func day(_ month: Int) throws -> Date {
        try Date("2026-\(month)-15T12:00:00Z", strategy: .iso8601)
    }

    /// Nobody hidden and nobody out of season comes on by themselves.
    @Test func theFirstOneThatMayComeOnOpens() throws {
        let settings = launch(Store([:]))
        let december = try Self.day(12)
        #expect(settings.opening(at: december) == "nebula")
        settings.setHidden("nebula", true)
        #expect(settings.opening(at: december) == "tunnel")
        let ids = VisualizerRegistry.shared.all.map(\.id)
        for id in ids where id != "holidays" { settings.setHidden(id, true) }
        #expect(
            try settings.opening(at: december) == "holidays" && settings.opening(at: Self.day(11)) == ids[0])
        // Somebody has to be on, even if they are all hidden.
        settings.setHidden("holidays", true)
        #expect(settings.opening(at: december) == ids[0])
    }

    /// What somebody has picked by hand comes on again in any month, until they hide it. Picking it although it is hidden
    /// says that they want it after all.
    @Test func whatWasPickedOpensUnlessItWasHiddenSince() throws {
        let store = Store([:])
        let june = try Date("2026-06-15T12:00:00Z", strategy: .iso8601)
        func opens() -> String { launch(store).opening(at: june) }
        launch(store).pick("holidays")
        #expect(opens() == "holidays")
        launch(store).setHidden("nebula", true)
        #expect(opens() == "holidays")
        launch(store).setHidden("holidays", true)
        #expect(opens() == "tunnel")
        launch(store).pick("holidays")
        #expect(opens() == "holidays")
        launch(store).setHidden("holidays", false)
        #expect(opens() == "holidays")
        launch(store).setHidden("holidays", true)
        #expect(opens() == "tunnel")
    }

    /// `make screenshots` names each of them on the command line, whoever is hidden on that Mac.
    @Test func whoeverIsNamedOnTheCommandLineOpens() {
        let store = Store(["visualizerID": "nebula", "hiddenVisualizers": ["bars", "nebula"]])
        #expect(launch(store).opening() == "tunnel")
        store.arguments = ["visualizerID": "bars"]
        #expect(launch(store).opening() == "bars")
    }

    /// Whoever turns "Change with the Music" off likes what is on. It stays, and it is there after the next launch, as is
    /// the one that somebody clicks in the gallery although it is on already (`keep-the-one-that-is-on`).
    @Test(arguments: [true, false])
    func turningItOffKeepsWhatIsOn(withTheSwitch: Bool) {
        let store = Store(["hasSeenWelcome": true, "sourceKind": "demo", "director": true])
        store.set("bars", forKey: "visualizerID")
        func launchApp() -> AppState { AppState.madeUp(store) }
        let app = launchApp()
        app.directVisualizer("tunnel")
        #expect(launchApp().visualizerID == "bars")
        if withTheSwitch { app.letDirectorChoose(false) } else { app.chooseVisualizer(app.visualizerID) }
        #expect(!app.director.isOn && app.visualizerID == "tunnel")
        let next = launchApp()
        #expect(next.visualizerID == "tunnel" && !next.director.isOn)
        next.letDirectorChoose(true)
        #expect(next.director.isOn && next.visualizerID == "tunnel" && launchApp().visualizerID == "tunnel")
    }

    // MARK: - Whom it can choose from

    @Test func theCastHasBothListsAndTheMonth() throws {
        let settings = launch(Store([:]))
        settings.setHidden("bars", true)
        settings.setFavorite("aurora", true)
        let days = ["2026-11-30T12:00:00Z": 11, "2026-12-15T12:00:00Z": 12]
        for (day, month) in days {
            let cast = settings.cast(at: try Date(day, strategy: .iso8601))
            #expect(cast.month == month && cast.allows("holidays") == (month == 12))
            #expect(cast.favorites == ["aurora"] && !cast.allows("bars") && cast.allows("nebula"))
            #expect(cast.all.count == VisualizerRegistry.shared.all.count)
        }
    }
}
