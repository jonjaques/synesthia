import Foundation
import Testing

@testable import Synesthia

struct PlayerIntegrationTests {
    /// A throwaway suite per test. What is stored in it looks the same to the app as
    /// what comes from the command line, where every value is a string too. The name is
    /// spelled out, because it is what people type.
    private func defaults(_ value: String?, _ name: String = #function) -> UserDefaults {
        let suite = "SynesthiaTests.\(name)"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let defaults = UserDefaults(suiteName: suite)!
        if let value { defaults.set(value, forKey: "playerIntegration") }
        return defaults
    }

    @Test func aLocalBuildHasItOnUntilToldOtherwise() {
        #expect(PlayerIntegration.isOn(builtIn: true, defaults: defaults(nil)))
        #expect(!PlayerIntegration.isOn(builtIn: true, defaults: defaults("NO")))
        #expect(PlayerIntegration.isOn(builtIn: true, defaults: defaults("YES")))
    }

    @Test(arguments: [nil, "NO", "YES"])
    func nothingTurnsItOnWhereItIsNotBuiltIn(value: String?) {
        #expect(!PlayerIntegration.isOn(builtIn: false, defaults: defaults(value)))
    }

    /// The test target has conditions of its own. Without this one, every test inside
    /// `#if PLAYER_INTEGRATION` compiles to nothing, and the suite passes without it.
    @Test func theTestsAreBuiltWithTheAppsCondition() {
        #if PLAYER_INTEGRATION
        let tests = true
        #else
        let tests = false
        #endif
        #expect(
            tests == PlayerIntegration.isBuiltIn,
            "set the same SWIFT_ACTIVE_COMPILATION_CONDITIONS for SynesthiaTests as for the app")
    }

    #if PLAYER_INTEGRATION
    @Test func theAppUnderTestIsALocalBuild() {
        #expect(PlayerIntegration.isBuiltIn)
        #expect(Bundle.main.bundleIdentifier == "com.jonjaques.Synesthia.debug")
    }
    #endif
}
