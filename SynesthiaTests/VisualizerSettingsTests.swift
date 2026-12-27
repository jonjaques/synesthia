import Foundation
import Testing

@testable import Synesthia

/// Tests for the persisted per-visualizer tuning store.
///
/// Everything here was untestable until `VisualizerSettings` took its
/// `UserDefaults` as a parameter, and it is the part of the app most likely to
/// fail *silently*: a decode that falls back, a legacy migration that
/// de-namespaces a key wrongly, a round-trip that only agrees because
/// `isDefault` normalizes first. None of those produce an error — they produce
/// a user whose look quietly reverted.
@MainActor
struct VisualizerSettingsTests {

    /// A throwaway suite per test, wiped on the way in.
    ///
    /// Suites persist in the test host's container between runs, so without the
    /// `removePersistentDomain` a test would read the *previous* run's writes
    /// and pass or fail depending on history. The `SynesthiaTests.` prefix also
    /// keeps the name away from the main bundle id, for which
    /// `UserDefaults(suiteName:)` returns nil.
    private func makeStore(_ name: String = #function) -> UserDefaults {
        let suite = "SynesthiaTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        return UserDefaults(suiteName: suite)!
    }

    private let nebula = NebulaVisualizer.descriptor

    private static func madeUp(
        _ id: String = "made-up", palette: Int = Palettes.prism, own: [SIMD3<Float>] = [],
        options: [VisualizerOption] = []
    ) -> VisualizerDescriptor {
        VisualizerDescriptor(
            id: id, name: id, tagline: "", palette: palette, ownColors: own, energy: 0...1, isBright: false,
            options: options
        ) { _, _, _ in throw VisualizerError.allocationFailed("not built here") }
    }

    @Test func tuningsRoundTripThroughTheStore() {
        let store = makeStore()
        let a = VisualizerSettings(defaults: store)
        a.update(nebula) {
            $0.sensitivity = 2.5
            $0.paletteIndex = 3
        }

        let b = VisualizerSettings(defaults: store)
        #expect(b.tuning(for: nebula).sensitivity == 2.5)
        #expect(b.tuning(for: nebula).paletteIndex == 3)
    }

    // MARK: - The palette

    /// Until somebody picks one, a visualizer has the palette that its descriptor names, and that counts as its
    /// default everywhere: in the options, for Reset, and in what the frame loop draws with.
    @Test func aVisualizerStartsWithThePaletteItNames() {
        for palette in [Palettes.prism, 2, Palettes.own] {
            let descriptor = Self.madeUp(palette: palette, own: Palettes.neon)
            let settings = VisualizerSettings(defaults: makeStore("\(#function).\(palette)"))
            #expect(settings.tuning(for: descriptor).paletteIndex == palette)
            #expect(settings.paletteBinding(descriptor).wrappedValue == palette)
            #expect(settings.isDefault(descriptor))

            // Moving a slider sets the whole tuning up, and picks nothing.
            settings.update(descriptor) { $0.speed = 2 }
            #expect(settings.tuning(for: descriptor).paletteIndex == palette)
            settings.paletteBinding(descriptor).wrappedValue = 4
            #expect(settings.tuning(for: descriptor).paletteIndex == 4 && !settings.isDefault(descriptor))
            settings.reset(descriptor)
            #expect(
                settings.tuning(for: descriptor).paletteIndex == palette && settings.isDefault(descriptor))
        }
    }

    /// Somebody who has set a visualizer up keeps the palette, whatever its descriptor names by now. That goes for
    /// Prism too, which is stored as 0 and mustn't pass for "nothing". The JSON is what 1.4 has written.
    @Test(arguments: [0, 3])
    func aStoredPaletteStays(stored: Int) {
        let store = makeStore("\(#function).\(stored)")
        let json = #"{"made-up":{"sensitivity":1,"speed":1,"paletteIndex":\#(stored),"options":{}}}"#
        store.set(Data(json.utf8), forKey: "VisualizerTunings")
        let descriptor = Self.madeUp(palette: 2)
        let settings = VisualizerSettings(defaults: store)
        #expect(settings.tuning(for: descriptor).paletteIndex == stored)
        #expect(settings.paletteBinding(descriptor).wrappedValue == stored)
        #expect(!settings.isDefault(descriptor))
    }

    /// Own is only for those that have colors of their own, and Cover only where there are covers. A stored one that
    /// isn't on offer shows as the default, because a `Picker` with no matching tag draws blank.
    @Test func onlyWhatAVisualizerCanShowIsOnOffer() {
        let (plain, colored) = (Self.madeUp("plain", palette: 3), Self.madeUp("colored", own: Palettes.neon))
        #expect(plain.palettes(hasCovers: false) == [0, 1, 2, 3, 4])
        #expect(plain.palettes(hasCovers: true) == [0, 1, 2, 3, 4, Palettes.cover])
        #expect(colored.palettes(hasCovers: false) == [0, 1, 2, 3, 4, Palettes.own])
        #expect(colored.palettes(hasCovers: true) == [0, 1, 2, 3, 4, Palettes.own, Palettes.cover])
        for descriptor in VisualizerRegistry.shared.all {
            #expect(
                descriptor.palettes(hasCovers: false).contains(descriptor.palette),
                "\(descriptor.id) begins with a Palette it doesn't have")
        }
        // These tests run where Players can be asked for covers. The App Store build can't.
        #expect(Palettes.hasCovers)

        let settings = VisualizerSettings(defaults: makeStore())
        for stored in [Palettes.own, 99, -1] {
            settings.update(plain) { $0.paletteIndex = stored }
            #expect(settings.paletteBinding(plain).wrappedValue == 3 && settings.isDefault(plain))
        }
    }

    /// The App Store build asks no Player for covers. But a file can bring one, and then there is something to pick, and
    /// it stays picked when the next file has none.
    @Test func aFileWithACoverPutsThePaletteOnOffer() {
        let plain = Self.madeUp("plain", palette: 3)
        let cover = CoverColors(.zero, .one, .zero, .one)
        #expect(plain.palettes(hasCovers: false, cover: nil, picked: 3) == [0, 1, 2, 3, 4])
        #expect(plain.palettes(hasCovers: false, cover: cover, picked: 3).last == Palettes.cover)
        #expect(plain.palettes(hasCovers: false, cover: nil, picked: Palettes.cover).last == Palettes.cover)
        #expect(plain.palettes(hasCovers: true, cover: nil, picked: 3).last == Palettes.cover)
    }

    // MARK: - What is stored

    /// A corrupt blob reverts every visualizer to defaults rather than
    /// crashing. That is the intended trade — the payload is cosmetic, and
    /// losing it beats refusing to launch.
    @Test func aCorruptBlobFallsBackToDefaultsRatherThanCrashing() {
        let store = makeStore()
        store.set(Data("not json".utf8), forKey: "VisualizerTunings")

        let settings = VisualizerSettings(defaults: store)
        #expect(settings.tuning(for: nebula) == VisualizerTuning())
    }

    /// A choice is persisted as the index of the chosen name. An index this
    /// version has no name for — a tuning written by a newer one — lands on the
    /// nearest choice, because a `Picker` with no matching tag draws blank. The
    /// value the shader gets has to land on the same one.
    @Test func aChoiceRoundTripsAsAnIndexAndClamps() {
        let settings = VisualizerSettings(defaults: makeStore())
        let option = VisualizerOption.choice(
            id: "wood", name: "Wood", choices: ["Oak", "Birch", "Pine"], defaultIndex: 1, slot: 0)
        let descriptor = Self.madeUp(options: [option])
        let binding = settings.binding(descriptor, choice: option)
        #expect(binding.wrappedValue == 1)

        binding.wrappedValue = 2
        #expect(settings.tuning(for: descriptor).options["wood"] == 2)
        #expect(binding.wrappedValue == 2)

        settings.update(descriptor) { $0.options["wood"] = 9 }
        #expect(binding.wrappedValue == 2)
        #expect(settings.tuning(for: descriptor).value(for: option) == 2)
    }

    @Test func legacySettingsCarryOntoEveryVisualizer() {
        let store = makeStore()
        store.set(
            [
                "sensitivity": 1.8, "speed": 0.5, "paletteIndex": 2,
                "options": ["bars.columns": 52.0, "tunnel.twist": 2.5],
            ] as [String: Any],
            forKey: "VisualizerSettings")

        let settings = VisualizerSettings(defaults: store)
        for descriptor in VisualizerRegistry.shared.all {
            #expect(settings.tuning(for: descriptor).sensitivity == 1.8)
            #expect(settings.tuning(for: descriptor).speed == 0.5)
            #expect(settings.tuning(for: descriptor).paletteIndex == 2)
        }
        let bars = BarsVisualizer.descriptor
        #expect(settings.tuning(for: bars).options["columns"] == 52.0)
        #expect(settings.tuning(for: TunnelVisualizer.descriptor).options["twist"] == 2.5)
        // De-namespacing must not leak the old key through.
        #expect(settings.tuning(for: bars).options["bars.columns"] == nil)
    }

    /// The migration is a fallback, not a merge: once anything has been saved
    /// under the current key, the legacy blob must never be consulted again.
    @Test func theNewKeyWinsOverTheLegacyOne() {
        let store = makeStore()
        store.set(["sensitivity": 1.8] as [String: Any], forKey: "VisualizerSettings")

        let first = VisualizerSettings(defaults: store)
        first.update(nebula) { $0.sensitivity = 3.0 }

        #expect(VisualizerSettings(defaults: store).tuning(for: nebula).sensitivity == 3.0)
    }

    /// The first assertion is the load-bearing one. `tuning(for:)` returns one
    /// *without options* for an unknown id while `reset` writes a fully populated
    /// one, and those only compare equal because `isDefault` normalizes first.
    /// Simplify `normalized(for:)` away and this line fails.
    ///
    /// The registry is iterated *inside* the test rather than through
    /// `@Test(arguments:)`, so a new visualizer is covered for free. The
    /// parameterized form can't be used: the arguments expression is evaluated
    /// outside the test's isolation, and `VisualizerRegistry.shared.all` is
    /// main-actor isolated like everything else here.
    @Test func resetReturnsToDefaultForEveryVisualizer() {
        for descriptor in VisualizerRegistry.shared.all {
            let id = descriptor.id
            let store = makeStore("\(#function).\(id)")
            let settings = VisualizerSettings(defaults: store)

            #expect(settings.isDefault(descriptor), "\(id): a fresh store should read as default")
            settings.update(descriptor) { $0.speed = 2.2 }
            #expect(!settings.isDefault(descriptor), "\(id): a changed speed is not default")
            settings.reset(descriptor)
            #expect(settings.isDefault(descriptor), "\(id): reset should return to default")
        }
    }

    @Test func anUnsetOptionReadsAsItsDeclaredDefault() {
        let store = makeStore()
        let settings = VisualizerSettings(defaults: store)
        guard let bars = VisualizerRegistry.shared.descriptor(id: "bars"),
            let columns = bars.options.first(where: { $0.id == "columns" })
        else {
            Issue.record("bars/columns is the fixture these tests are written against")
            return
        }

        #expect(settings.tuning(for: bars).value(for: columns) == columns.defaultValue)
    }
}
