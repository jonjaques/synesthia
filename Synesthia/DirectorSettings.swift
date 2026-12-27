import Foundation
import Observation

/// Whether the Director is on, whom it leaves out and whom it likes best, kept in `UserDefaults`.
///
/// The two lists hold the ids of visualizers. One that this version doesn't have stays on its list and does no harm.
@Observable
final class DirectorSettings {
    /// What the user has set.
    var isOn: Bool { didSet { defaults.set(isOn, forKey: Self.isOnKey) } }
    /// Never picked by the Director. Anybody can still pick them by hand.
    private(set) var hidden: Set<String> {
        didSet { defaults.set(hidden.sorted(), forKey: Self.hiddenKey) }
    }
    /// Picked twice as often as the others.
    private(set) var favorites: Set<String> {
        didSet { defaults.set(favorites.sorted(), forKey: Self.favoritesKey) }
    }

    private let defaults: UserDefaults
    private static let isOnKey = "director"
    private static let hiddenKey = "hiddenVisualizers"
    private static let favoritesKey = "favoriteVisualizers"

    /// `domain` is where `defaults` writes to.
    init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        self.defaults = defaults
        Self.takeOver(from: Stored(defaults: defaults, domain: domain), to: defaults)
        // Asked like this, so that `-director NO` on the command line counts for as long as the app runs.
        isOn = defaults.bool(forKey: Self.isOnKey)
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        favorites = Set(defaults.stringArray(forKey: Self.favoritesKey) ?? [])
    }

    /// Whether the canvas changes by itself. With Reduce Motion it never does, and the setting stays as it is: a canvas
    /// that changes completely, again and again, is what Reduce Motion is there to prevent.
    func directs(reduceMotion: Bool) -> Bool { isOn && !reduceMotion }

    func setHidden(_ id: String, _ isHidden: Bool) {
        if isHidden { hidden.insert(id) } else { hidden.remove(id) }
    }

    func setFavorite(_ id: String, _ isFavorite: Bool) {
        if isFavorite { favorites.insert(id) } else { favorites.remove(id) }
    }

    /// Whom the Director can choose from.
    func cast(of all: [VisualizerDescriptor] = VisualizerRegistry.shared.all, at date: Date = .now) -> Cast {
        // Whatever calendar the Mac is set to, Holidays belongs in this one's December.
        let month = Calendar(identifier: .gregorian).component(.month, from: date)
        return Cast(all: all, hidden: hidden, favorites: favorites, month: month)
    }

    // MARK: - From 1.4

    /// The first launch of 2.0 decides, and writes it down. Up to 1.4 the Automatic Switch was off, and that was only
    /// written down when somebody touched it. So somebody who has seen the welcome sheet and has no setting had it
    /// off. Whoever starts Synesthia for the first time gets the Director.
    private static func takeOver(from stored: Stored, to defaults: UserDefaults) {
        guard stored[isOnKey] == nil else { return }
        let hasUsedIt = stored["hasSeenWelcome"] as? Bool ?? false
        defaults.set(stored["automaticSwitch"] as? Bool ?? !hasUsedIt, forKey: isOnKey)
        if let excluded = stored["automaticSwitchExcluded"] as? [String], stored[hiddenKey] == nil {
            defaults.set(excluded, forKey: hiddenKey)
        }
    }

    /// What an earlier launch has written down. `make screenshots` passes settings on the command line, and those are
    /// what `UserDefaults` answers with first. They say nothing about who uses the app.
    private struct Stored {
        let defaults: UserDefaults
        let domain: String?

        subscript(_ key: String) -> Any? {
            guard defaults.volatileDomain(forName: UserDefaults.argumentDomain)[key] != nil else {
                return defaults.object(forKey: key)
            }
            return domain.flatMap { defaults.persistentDomain(forName: $0) }?[key]
        }
    }
}
