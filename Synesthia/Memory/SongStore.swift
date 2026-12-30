#if PLAYER_INTEGRATION

import Foundation
import Synchronization
import os

/// What is kept of a song: its Song Map, and a signature to find it by. No sound, no title and no artist.
nonisolated struct LearnedSong: Sendable {
    var map: SongMap
    var signature: Data
}

/// The remembered songs, on disk and in memory.
///
/// There is a file for each, under a random name. Its date says when the song was last heard, and that is all there is
/// about when.
///
/// Any thread may ask, but not for everything. `rebuild` and `look` take long. `add`, `map`, `recount` and `forget` go to
/// the disk, and so do `touch` and `remove`, each for a single file. Whoever wants something else has to wait for them,
/// because nearly all of it is behind one lock: 38 ms at worst, while a thousand songs are being forgotten. `count`,
/// `ticket`, `isUpToDate` and `length` cost nothing but that. So the main thread asks for those twice a second, and for a
/// map never.
///
/// `forget` is final. Whoever began to learn a song before that has a `Ticket` from before that, which no longer counts.
nonisolated final class SongStore: Sendable {
    /// `scripts/check-build.sh` looks for this name to tell whether this file is in an app. It has to be longer than 15
    /// bytes for that.
    static let folderName = "Remembered Songs"
    static let suffix = "song"

    /// In the app's container.
    static var folder: URL {
        URL.applicationSupportDirectory.appending(path: folderName, directoryHint: .isDirectory)
    }

    struct Ticket: Sendable, Equatable {
        fileprivate var number = 0
    }

    /// What is in a file. The two parts are data of their own, because reading a map takes a while and the catalog
    /// doesn't need it.
    private struct Content: Codable {
        /// Of the rules by which the map was made.
        var version = SongMap.version
        /// Of the song, in seconds.
        var length: Double
        var map: Data
        var signature: Data
    }

    private struct State {
        var ticket = Ticket()
        /// Counts what comes and goes.
        var changes = 0
        /// How many songs there are.
        var count = 0
        var catalog: (any FinderCatalog)?
        /// In seconds, of the songs in the catalog.
        var lengths: [UUID: Double] = [:]
        /// The `changes` that the catalog knows about.
        var known = -1
        /// The last map somebody wanted. They want it again with every lookup.
        var latest: (song: UUID, map: SongMap)?
    }

    let folder: URL
    private let capacity: Int
    private let finder: any SongFinder
    private let now: @Sendable () -> Date
    private let state = Mutex(State())
    private let log = Logger(subsystem: "com.jonjaques.Synesthia", category: "song-memory")

    /// `now` is what the files are dated by.
    init(
        folder: URL, capacity: Int = 1_000, finder: any SongFinder = ShazamFinder(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        (self.folder, self.capacity, self.finder, self.now) = (folder, capacity, finder, now)
    }

    var count: Int { state.withLock(\.count) }
    /// Counts the files, for whoever only wants to know that.
    func recount() -> Int {
        state.withLock { state in
            state.count = files().count
            return state.count
        }
    }
    /// Good until everything is forgotten.
    var ticket: Ticket { state.withLock(\.ticket) }
    /// Whether every song that is here can be found.
    var isUpToDate: Bool { state.withLock { $0.known == $0.changes } }

    // MARK: - Coming and going

    /// Nil if everything has been forgotten since the ticket, or if it can't be written.
    @discardableResult
    func add(_ song: LearnedSong, with ticket: Ticket) -> UUID? {
        let id = UUID()
        do {
            let content = try Content(
                length: song.map.length, map: song.map.propertyList(), signature: song.signature)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            let data = try encoder.encode(content)
            // Whoever forgets waits for this, or a file would come after that.
            return try state.withLock { state in
                guard state.ticket == ticket else { return nil }
                try makeFolder()
                try data.write(to: url(of: id), options: .atomic)
                date(id)
                state.count = letGo()
                state.changes += 1
                return id
            }
        } catch {
            log.error(
                "couldn't keep a song: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
            )
            return nil
        }
    }

    /// The song has been heard again.
    func touch(_ song: UUID) { state.withLock { _ in date(song) } }

    func remove(_ song: UUID) {
        state.withLock { state in
            guard (try? FileManager.default.removeItem(at: url(of: song))) != nil else { return }
            state.count -= 1
            state.changes += 1
            if state.latest?.song == song { state.latest = nil }
        }
    }

    /// Every song, and whatever is on its way.
    func forget() {
        state.withLock { state in
            let (number, changes) = (state.ticket.number + 1, state.changes + 1)
            state = State(ticket: Ticket(number: number), changes: changes)
            do {
                try FileManager.default.removeItem(at: folder)
            } catch CocoaError.fileNoSuchFile {
                // There has never been one.
            } catch {
                log.error(
                    "couldn't forget: \((error as NSError).domain, privacy: .public) \((error as NSError).code)"
                )
            }
        }
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var (folder, values) = (folder, URLResourceValues())
        // Every song in it can be learned again.
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
    }

    private func url(of song: UUID) -> URL {
        folder.appending(path: song.uuidString).appendingPathExtension(Self.suffix)
    }

    /// Both dates, or the other one would say when the song was first heard.
    private func date(_ song: UUID) {
        let date = now()
        try? FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date], ofItemAtPath: url(of: song).path)
    }

    /// The songs beyond the capacity, those first that haven't been heard for longest. Returns how many there are left.
    private func letGo() -> Int {
        let songs = files()
        guard songs.count > capacity else { return songs.count }
        for song in songs.sorted(by: { $0.date < $1.date }).prefix(songs.count - capacity) {
            try? FileManager.default.removeItem(at: song.url)
        }
        return capacity
    }

    private func files() -> [(url: URL, date: Date)] {
        let urls =
            (try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            return (url, values?.contentModificationDate ?? .distantPast)
        }
    }

    // MARK: - Finding them again

    /// Makes the catalog anew from the files, if a song has come or gone. ShazamKit has no other way. Until it is ready the
    /// old one goes on being asked.
    ///
    /// The folder is the app's own, so whatever can't be read, or was made by older rules, goes.
    @concurrent
    func rebuild() async {
        while !Task.isCancelled {
            let (changes, isUpToDate) = state.withLock { ($0.changes, $0.known == $0.changes) }
            guard !isUpToDate else { return }
            let catalog = finder.catalog()
            var lengths: [UUID: Double] = [:]
            var broken: [URL] = []
            for (url, _) in files() {
                // Another song has come or gone, or all of them have.
                guard !Task.isCancelled, state.withLock({ $0.changes == changes }) else { break }
                autoreleasepool {
                    guard let song = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
                        url.pathExtension == Self.suffix, let content = Self.content(of: url),
                        (try? catalog.add(song, signature: content.signature)) != nil
                    else { return broken.append(url) }
                    lengths[song] = content.length
                }
            }
            state.withLock { state in
                guard !Task.isCancelled, state.changes == changes else { return }
                for url in broken { try? FileManager.default.removeItem(at: url) }
                (state.catalog, state.lengths, state.count) = (catalog, lengths, lengths.count)
                state.known = changes
            }
        }
    }

    private static func content(of url: URL) -> Content? {
        guard let data = try? Data(contentsOf: url),
            let content = try? PropertyListDecoder().decode(Content.self, from: data),
            content.version == SongMap.version
        else { return nil }
        return content
    }

    /// Which of the songs this could be, the likeliest first.
    func look(for sound: SoundWindow) async throws -> [Sighting] {
        guard let catalog = state.withLock(\.catalog) else { return [] }
        return try await catalog.look(for: sound)
    }

    /// In seconds. Nil for a song that nobody can find.
    func length(of song: UUID) -> Double? { state.withLock { $0.lengths[song] } }

    /// Nil if it is gone. One that can't be read is thrown away.
    func map(of song: UUID) -> SongMap? {
        let (latest, ticket) = state.withLock { ($0.latest, $0.ticket) }
        if let latest, latest.song == song { return latest.map }
        guard let content = Self.content(of: url(of: song)), let map = try? SongMap(propertyList: content.map)
        else {
            remove(song)
            return nil
        }
        state.withLock { if $0.ticket == ticket { $0.latest = (song, map) } }
        return map
    }

    /// Lets go of what is in memory. The files stay.
    func rest() {
        state.withLock { ($0.catalog, $0.lengths, $0.known, $0.latest) = (nil, [:], -1, nil) }
    }
}

#endif
