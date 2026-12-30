import Foundation

/// Settings for one test. They are in memory and gone with it, and whoever makes a second app with them has its next
/// launch.
///
/// A suite of `UserDefaults` for each test would be a file in the container of the Debug app that is there for good:
/// `removePersistentDomain` empties it and leaves it. There were 68,000 of them on one Mac. And while many tests ran,
/// `cfprefsd` ran out of file handles over them, and no app could store a setting any more.
nonisolated class OwnDefaults: UserDefaults, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]

    init(_ stored: [String: Any] = [:]) {
        super.init(suiteName: nil)!
        for (key, value) in stored { set(value, forKey: key) }
    }

    /// Everything that is in it.
    var stored: [String: Any] { lock.withLock { values } }

    // All the other ways in and out of `UserDefaults` go through these three.
    override func object(forKey key: String) -> Any? { lock.withLock { values[key] } }

    override func set(_ value: Any?, forKey key: String) {
        // The real ones throw an exception at anything else.
        precondition(value.map { PropertyListSerialization.propertyList($0, isValidFor: .binary) } ?? true)
        lock.withLock { values[key] = value }
    }

    override func removeObject(forKey key: String) { set(nil, forKey: key) }
}
