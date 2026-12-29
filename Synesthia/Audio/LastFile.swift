import Foundation

/// The file that was chosen last. After a relaunch a sandboxed app may only open it again with a bookmark that was made
/// while it still could.
///
/// Opening one has macOS look for the file, and that can take as long as a server takes that doesn't answer. So nobody
/// asks before somebody wants the file, and then never on the main thread. Nothing is mounted for it either: a launch
/// would bring back a disk image that was put away on purpose. A file that isn't there can be on a drive that somebody
/// plugs in tomorrow, so its bookmark stays until another file is chosen.
final class LastFile {
    enum Finding: Equatable {
        case found(URL)
        /// Not where it was, or nobody could say in time. What it is called.
        case missing(String)
        /// Nobody has chosen one, or somebody has just chosen another.
        case none
    }

    /// What comes of a bookmark: the file, and a new bookmark if this one is out of date.
    nonisolated struct Opened: Sendable {
        let url: URL
        var fresh: Data?
    }

    nonisolated static let options: URL.BookmarkResolutionOptions = [
        .withSecurityScope, .withoutMounting, .withoutUI,
    ]
    private static let key = "audioFileBookmark"

    private let defaults: UserDefaults
    private let limit: Duration
    private let open: @Sendable (Data) throws -> Opened
    private let queue = DispatchQueue(label: "synesthia.last-file", qos: .userInitiated)
    /// The one that this app may read at the moment.
    private var readable: URL?
    /// The last look hasn't come back, and nobody waits for it any longer.
    private var hangs = false
    /// It has come back after all, and has found the file.
    var onLateFind: ((URL) -> Void)?

    /// After `limit` a file counts as missing. The tests bring an `open` that takes its time.
    init(
        defaults: UserDefaults, limit: Duration = .seconds(10),
        open: @escaping @Sendable (Data) throws -> Opened = LastFile.open
    ) {
        (self.defaults, self.limit, self.open) = (defaults, limit, open)
    }

    /// What it is called, wherever it is. Nil if there is none.
    var name: String? { bookmark.map(Self.name) }

    private var bookmark: Data? { defaults.data(forKey: Self.key) }

    /// From now on it is this one, which the user has just chosen. If macOS makes no bookmark of it, it plays all the
    /// same and isn't there after a relaunch.
    func keep(_ url: URL) {
        letGo()
        defaults.set(try? Self.bookmark(of: url), forKey: Self.key)
    }

    /// Looks for it, and opens it for this app if it is there.
    func find() async -> Finding {
        guard let bookmark else { return .none }
        // Another look would only stand in line behind the one that hangs, and take as long again.
        guard !hangs else { return .missing(Self.name(in: bookmark)) }
        var opened: Opened?
        do {
            opened = try await queue.run(within: limit) { [open] in
                try open(bookmark)
            } late: { opened in
                Task { @MainActor in
                    if case .found(let url) = self.finding(opened, by: bookmark) { self.onLateFind?(url) }
                }
            }
        } catch AudioSourceError.notAnswering {
            hangs = true
            // The queue gets to this when that look has come back.
            queue.async { Task { @MainActor in self.hangs = false } }
        } catch {}
        return finding(opened, by: bookmark)
    }

    private func finding(_ opened: Opened?, by bookmark: Data) -> Finding {
        guard bookmark == self.bookmark else {
            opened?.url.stopAccessingSecurityScopedResource()
            return .none
        }
        guard let opened else { return .missing(Self.name(in: bookmark)) }
        letGo()
        readable = opened.url
        if let fresh = opened.fresh { defaults.set(fresh, forKey: Self.key) }
        return .found(opened.url)
    }

    private func letGo() {
        readable?.stopAccessingSecurityScopedResource()
        readable = nil
    }

    private nonisolated static func open(_ bookmark: Data) throws -> Opened {
        var isStale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: options, bookmarkDataIsStale: &isStale)
        guard url.startAccessingSecurityScopedResource() else { throw CocoaError(.fileReadNoPermission) }
        // It works all the same, as long as somebody makes a new one of it.
        return Opened(url: url, fresh: isStale ? try? self.bookmark(of: url) : nil)
    }

    private nonisolated static func bookmark(of url: URL) throws -> Data {
        try url.bookmarkData(options: .withSecurityScope)
    }

    /// Reads it out of the bookmark and asks the disk nothing.
    private static func name(in bookmark: Data) -> String {
        URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: bookmark)?.name ?? "The file"
    }
}
