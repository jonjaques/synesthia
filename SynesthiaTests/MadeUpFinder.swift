import Foundation
import Synchronization

@testable import Synesthia

#if PLAYER_INTEGRATION

/// Finds songs without ShazamKit, because it is told what is playing. A signature is the name of the song.
///
/// It can keep an answer to itself for a while. Tests that want to know how good ShazamKit is have the real one, and stay
/// off CI.
nonisolated final class MadeUpFinder: SongFinder {
    /// A song, and where in it the music is.
    typealias Place = (name: String, position: Double)

    private struct State {
        var playing: @Sendable (Double) -> Place? = { _ in nil }
        var lookups = 0
        var isHolding = false
        var held: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    /// How often it was asked about what is playing.
    var lookups: Int { state.withLock(\.lookups) }
    /// What is heard at a host time. Up to 1,000 it is one in the last recording, whose times are those of its song.
    func hear(_ playing: @escaping @Sendable (Double) -> Place?) { state.withLock { $0.playing = playing } }

    /// From now on every answer waits for `letGo`. It is still about what was heard when somebody asked.
    func hold() { state.withLock { $0.isHolding = true } }
    var waiting: Int { state.withLock(\.held.count) }
    func letGo() {
        let held = state.withLock { state in
            defer { (state.isHolding, state.held) = (false, []) }
            return state.held
        }
        for one in held { one.resume() }
    }

    private func wait() async {
        await withCheckedContinuation { go in
            let holds = state.withLock { state in
                if state.isHolding { state.held.append(go) }
                return state.isHolding
            }
            if !holds { go.resume() }
        }
    }

    func signature(of recording: Recording) throws -> Data {
        let name = state.withLock { $0.playing(recording.start + 1)?.name }
        return try Data(name.unwrapped().utf8)
    }

    func catalog() -> any FinderCatalog { Catalog(finder: self) }

    private func place(at time: Double) -> Place? {
        state.withLock { state in
            if time > 1_000 { state.lookups += 1 }
            return state.playing(time)
        }
    }

    private final class Catalog: FinderCatalog {
        private let songs = Mutex<[UUID: String]>([:])
        private let finder: MadeUpFinder

        init(finder: MadeUpFinder) { self.finder = finder }

        func add(_ song: UUID, signature: Data) throws {
            let name = try String(data: signature, encoding: .utf8).unwrapped()
            songs.withLock { $0[song] = name }
        }

        func look(for sound: SoundWindow) async throws -> [Sighting] {
            let place = finder.place(at: sound.end)
            await finder.wait()
            guard let place else { return [] }
            return songs.withLock { songs in
                songs.filter { $0.value == place.name }.map {
                    Sighting(song: $0.key, position: place.position, time: sound.end)
                }
            }
        }
    }
}

nonisolated extension Optional {
    fileprivate func unwrapped() throws -> Wrapped {
        guard let self else { throw CocoaError(.coderValueNotFound) }
        return self
    }
}

#endif
