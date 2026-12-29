import Foundation
import Observation

/// Whether the Director is on, whom it leaves out and whom it likes best, and whom somebody has picked by hand. All of
/// it is kept in `UserDefaults`.
///
/// Those are the ids of visualizers. One that this version doesn't have stays where it is and does no harm.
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

    /// The last one that somebody has picked by hand. The Director's own picks aren't written down.
    private var picked: String? { didSet { defaults.set(picked, forKey: Self.pickedKey) } }
    /// Whether that was hidden already, and they wanted it all the same. Otherwise it was hidden after that, and they
    /// don't want it any more.
    private var pickedThoughHidden: Bool {
        didSet { defaults.set(pickedThoughHidden, forKey: Self.pickedThoughHiddenKey) }
    }

    private let defaults: UserDefaults
    /// Whether the command line names one, as `make screenshots` does. That is a pick like any other.
    private let isNamed: Bool
    private static let isOnKey = "director"
    private static let hiddenKey = "hiddenVisualizers"
    private static let favoritesKey = "favoriteVisualizers"
    private static let pickedKey = "visualizerID"
    private static let pickedThoughHiddenKey = "pickedThoughHidden"

    /// `domain` is where `defaults` writes to.
    init(defaults: UserDefaults = .standard, domain: String? = Bundle.main.bundleIdentifier) {
        self.defaults = defaults
        Self.takeOver(from: Stored(defaults: defaults, domain: domain), to: defaults)
        // Asked like this, so that `-director NO` on the command line counts for as long as the app runs.
        isOn = defaults.bool(forKey: Self.isOnKey)
        hidden = Set(defaults.stringArray(forKey: Self.hiddenKey) ?? [])
        favorites = Set(defaults.stringArray(forKey: Self.favoritesKey) ?? [])
        picked = defaults.string(forKey: Self.pickedKey)
        pickedThoughHidden = defaults.bool(forKey: Self.pickedThoughHiddenKey)
        isNamed = defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Self.pickedKey] != nil
    }

    /// Whether the canvas changes by itself. With Reduce Motion it never does, and the setting stays as it is: a canvas
    /// that changes completely, again and again, is what Reduce Motion is there to prevent.
    func directs(reduceMotion: Bool) -> Bool { isOn && !reduceMotion }

    func setHidden(_ id: String, _ isHidden: Bool) {
        if isHidden { hidden.insert(id) } else { hidden.remove(id) }
        if id == picked { pickedThoughHidden = false }
    }

    /// Somebody has picked this one by hand. It stays, so the Director is off from here on.
    func pick(_ id: String) {
        picked = id
        pickedThoughHidden = hidden.contains(id)
        isOn = false
    }

    /// Who is on when the app opens: whoever was picked last, unless they have been hidden since. Nobody else who is
    /// hidden or not in season comes on by themselves, at a launch as little as later.
    func opening(
        of all: [VisualizerDescriptor] = VisualizerRegistry.shared.all, at date: Date = .now
    ) -> String {
        let isHiddenSince = picked.map(hidden.contains) == true && !pickedThoughHidden && !isNamed
        return cast(of: all, at: date).opening(picked: isHiddenSince ? nil : picked)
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

    /// Whether 2.0 has never been open with these settings. That is over as soon as there are `DirectorSettings` for
    /// them, so whoever wants to know asks before that.
    static func isFirstLaunch(
        with defaults: UserDefaults, domain: String? = Bundle.main.bundleIdentifier
    ) -> Bool {
        Stored(defaults: defaults, domain: domain)[isOnKey] == nil
    }

    /// The first launch of 2.0 decides, and writes it down. Up to 1.4 the Automatic Switch was off, and that was only
    /// written down when somebody touched it. So somebody who has seen the welcome sheet and has no setting had it
    /// off. Whoever starts Synesthia for the first time gets the Director.
    ///
    /// Whoever took no part in the Automatic Switch is hidden now. 1.4 opened with the visualizer that was picked last
    /// all the same, and so does this one.
    private static func takeOver(from stored: Stored, to defaults: UserDefaults) {
        guard stored[isOnKey] == nil else { return }
        let hasUsedIt = stored["hasSeenWelcome"] as? Bool ?? false
        defaults.set(stored["automaticSwitch"] as? Bool ?? !hasUsedIt, forKey: isOnKey)
        if let excluded = stored["automaticSwitchExcluded"] as? [String], stored[hiddenKey] == nil {
            defaults.set(excluded, forKey: hiddenKey)
            defaults.set(
                (stored[pickedKey] as? String).map(excluded.contains) ?? false, forKey: pickedThoughHiddenKey)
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
