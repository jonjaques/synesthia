import Foundation
import Synchronization
import Testing

@testable import Synesthia

#if PLAYER_INTEGRATION

/// The folder of the remembered songs, with a catalog that needs no ShazamKit.
nonisolated struct SongStoreTests {
    /// What a day is made of is up to a test.
    private final class Calendar: Sendable {
        private let day = Mutex(0)
        func next() { day.withLock { $0 += 1 } }
        var today: Date { day.withLock { Date(timeIntervalSince1970: 86_400 * Double($0)) } }
    }

    private struct Shelf {
        let folder = URL.temporaryDirectory.appending(path: "SongStoreTests-\(UUID().uuidString)/Songs")
        let calendar = Calendar()
        let finder = MadeUpFinder()
        let store: SongStore

        /// The song "a" is what is playing.
        init(capacity: Int = 1_000) {
            finder.hear { _ in ("a", 10) }
            store = SongStore(
                folder: folder, capacity: capacity, finder: finder, now: { [calendar] in calendar.today })
        }

        func found() async throws -> [UUID] {
            try await store.look(for: SoundWindow(samples: [0], start: 2_000)).map(\.song)
        }

        /// A song whose signature is its name.
        func add(_ name: String, map: SongMap) throws -> UUID {
            calendar.next()
            return try #require(
                store.add(LearnedSong(map: map, signature: Data(name.utf8)), with: store.ticket))
        }

        var files: [URL] {
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        }

        func clear() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    }

    private static func map(_ length: Double = 200) throws -> SongMap {
        let beats = Array(stride(from: 0.5, to: length, by: 0.5))
        return try #require(
            SongMap(
                length: length, beats: beats, bars: stride(from: 0, to: beats.count, by: 4).map { beats[$0] },
                sections: [0.5], drops: [], builds: [], playing: Data(count: Int(80 * length)),
                loudness: beats.map { _ in -10 }))
    }

    // MARK: - What is on the disk

    @Test func aSongIsOneFileUnderARandomName() async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        #expect(shelf.files.isEmpty && shelf.store.count == 0)
        let map = try Self.map()
        let song = try shelf.add("the signature", map: map)
        #expect(shelf.files.map(\.lastPathComponent) == ["\(song.uuidString).song"])
        #expect(try shelf.add("the signature", map: map) != song)
        #expect(shelf.store.count == 2 && shelf.store.map(of: song) == map)

        // The next launch finds it again.
        let next = SongStore(folder: shelf.folder, finder: MadeUpFinder())
        #expect(next.count == 0 && next.recount() == 2 && !next.isUpToDate)
        await next.rebuild()
        #expect(next.count == 2 && next.isUpToDate)
        #expect(next.map(of: song) == map && next.length(of: song) == 200)
    }

    /// Everything that is in a file, and that it is nothing else. The dates say when it was heard last, and not when it
    /// was heard first.
    @Test func thereIsNothingInAFileButTheMapAndTheSignature() throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let map = try Self.map()
        let song = try shelf.add("the signature", map: map)
        shelf.calendar.next()
        shelf.store.touch(song)
        let file = try #require(shelf.files.first)
        let content = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil)
                as? [String: Any])
        #expect(Set(content.keys) == ["version", "length", "map", "signature"])
        #expect(content["version"] as? Int == SongMap.version && content["length"] as? Double == 200)
        #expect(content["signature"] as? Data == Data("the signature".utf8))
        #expect(try SongMap(propertyList: #require(content["map"] as? Data)) == map)

        let dates = try file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        #expect(dates.creationDate == shelf.calendar.today)
        #expect(dates.contentModificationDate == shelf.calendar.today)
        // What Time Machine goes by. On CI `isExcludedFromBackup` says no all the same.
        let mark = getxattr(
            shelf.folder.path, "com.apple.metadata:com_apple_backup_excludeItem", nil, 0, 0, 0)
        #expect(mark > 0, "\(String(cString: strerror(errno)))")
    }

    /// `check-build.sh` can't see a name of 15 bytes or fewer.
    @Test func theFolderIsInTheContainerAndCanBeLookedFor() {
        #expect(SongStore.folder.path.hasSuffix("/Library/Application Support/\(SongStore.folderName)"))
        #expect(SongStore.folder.path.contains("/Library/Containers/"))
        #expect(SongStore.folderName.utf8.count > 15)
    }

    // MARK: - When it is full

    @Test func theSongNotHeardForLongestGoes() async throws {
        let shelf = Shelf(capacity: 3)
        defer { shelf.clear() }
        let map = try Self.map()
        let (a, b, c) = try (shelf.add("a", map: map), shelf.add("b", map: map), shelf.add("c", map: map))
        shelf.calendar.next()
        shelf.store.touch(a)
        let d = try shelf.add("d", map: map)
        #expect(shelf.store.count == 3 && shelf.store.map(of: b) == nil)
        let e = try shelf.add("e", map: map)
        await shelf.store.rebuild()
        #expect(shelf.store.count == 3 && shelf.store.length(of: c) == nil)
        for song in [a, d, e] { #expect(shelf.store.length(of: song) == 200) }
        #expect(shelf.files.count == 3)
    }

    // MARK: - Forgetting

    @Test func forgettingLeavesNothing() async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let map = try Self.map()
        let song = try shelf.add("a", map: map)
        await shelf.store.rebuild()
        #expect(try await shelf.found() == [song])
        let before = shelf.store.ticket
        shelf.store.forget()
        #expect(!FileManager.default.fileExists(atPath: shelf.folder.path))
        #expect(
            shelf.store.count == 0 && shelf.store.map(of: song) == nil && shelf.store.length(of: song) == nil)
        #expect(try await shelf.found().isEmpty)
        // Somebody was still learning one.
        #expect(shelf.store.add(LearnedSong(map: map, signature: Data()), with: before) == nil)
        #expect(!FileManager.default.fileExists(atPath: shelf.folder.path))
        // Twice does no harm, and afterwards it can begin anew.
        shelf.store.forget()
        _ = try shelf.add("b", map: map)
        #expect(shelf.store.count == 1)
    }

    /// The catalog is being made while everything is forgotten.
    @Test func aCatalogThatIsOnItsWayBringsNothingBack() async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let map = try Self.map()
        for _ in 0..<50 { _ = try shelf.add("a", map: map) }
        let store = shelf.store
        async let rebuilt: Void = store.rebuild()
        store.forget()
        await rebuilt
        #expect(store.count == 0 && !FileManager.default.fileExists(atPath: shelf.folder.path))
        #expect(try await shelf.found().isEmpty)
    }

    @Test func oneSongCanGoAlone() async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let map = try Self.map()
        let (a, b) = try (shelf.add("a", map: map), shelf.add("b", map: map))
        await shelf.store.rebuild()
        shelf.store.remove(a)
        #expect(shelf.store.count == 1 && !shelf.store.isUpToDate && shelf.store.map(of: a) == nil)
        await shelf.store.rebuild()
        #expect(shelf.store.length(of: a) == nil && shelf.store.length(of: b) == 200)
        #expect(try await shelf.found().isEmpty)
    }

    /// Only what is in memory goes, and the files are read again.
    @Test func restingKeepsTheFiles() async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let song = try shelf.add("a", map: Self.map())
        await shelf.store.rebuild()
        shelf.store.rest()
        #expect(shelf.store.length(of: song) == nil && !shelf.store.isUpToDate)
        #expect(try await shelf.found().isEmpty)
        await shelf.store.rebuild()
        #expect(try await shelf.found() == [song] && shelf.store.length(of: song) == 200)
    }

    // MARK: - Broken files

    /// The app was stopped in the middle of something, the disk is old, or the rules have changed.
    @Test(arguments: ["empty", "cut", "garbage", "of older rules", "without a signature", "not a song"])
    func aFileThatIsNoUseIsThrownAway(what: String) async throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let map = try Self.map()
        let (good, bad) = try (shelf.add("a", map: map), shelf.add("b", map: map))
        let url = shelf.folder.appending(path: "\(bad.uuidString).song")
        let data = try Data(contentsOf: url)
        var content = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        switch what {
        case "empty": try Data().write(to: url)
        case "cut": try data.prefix(data.count / 2).write(to: url)
        case "garbage": try Data((0..<5_000).map { _ in UInt8.random(in: 0...255) }).write(to: url)
        case "of older rules", "without a signature":
            if what == "of older rules" {
                content["version"] = SongMap.version - 1
            } else {
                content["signature"] = nil
            }
            try PropertyListSerialization.data(fromPropertyList: content, format: .binary, options: 0)
                .write(to: url)
        default: try data.write(to: shelf.folder.appending(path: "Teardrop.song"))
        }
        let next = SongStore(folder: shelf.folder, finder: MadeUpFinder())
        await next.rebuild()
        #expect(next.length(of: good) == 200 && next.map(of: good) == map)
        #expect(next.count == (what == "not a song" ? 2 : 1) && shelf.files.count == next.count)
    }

    /// The catalog doesn't look into the map. Whoever wants it finds out.
    @Test func aSongWithABrokenMapGoesWhenItIsWanted() throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let song = try shelf.add("a", map: Self.map())
        let url = try #require(shelf.files.first)
        var content = try #require(
            PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
                as? [String: Any])
        content["map"] = Data("no map".utf8)
        try PropertyListSerialization.data(fromPropertyList: content, format: .binary, options: 0).write(
            to: url)
        let next = SongStore(folder: shelf.folder, finder: MadeUpFinder())
        #expect(next.map(of: song) == nil && shelf.files.isEmpty)
    }

    /// A disk that is full, or a folder that somebody has put a file in the place of.
    @Test func aSongThatCannotBeWrittenIsNoCrash() throws {
        let shelf = Shelf()
        defer { shelf.clear() }
        let place = shelf.folder
        try FileManager.default.createDirectory(
            at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: place)
        #expect(
            try shelf.store.add(LearnedSong(map: Self.map(), signature: Data()), with: shelf.store.ticket)
                == nil)
        #expect(shelf.store.count == 0)
    }
}

#endif
