#if PLAYER_INTEGRATION

import AVFAudio
import Foundation
import ShazamKit
import Synchronization

/// A remembered song and where in it the music is, as one lookup has it.
nonisolated struct Sighting: Sendable, Equatable {
    var song: UUID
    /// In seconds from the start of the song, at the host time `time`, which is when the sound of the lookup ended.
    var position: Double
    var time: Double
    /// Whether the last Reading has heard the beats that the song has there. A finder doesn't know. `SongMemory` finds out.
    var hasTheBeat = false
}

/// Knows songs by their sound. The tests have one that is told what is playing.
nonisolated protocol SongFinder: Sendable {
    /// Of a whole song.
    func signature(of recording: Recording) throws -> Data
    func catalog() -> any FinderCatalog
}

/// The songs to look among. It is filled first and asked after that, because ShazamKit takes no more songs once somebody
/// has asked, and can't let go of one.
nonisolated protocol FinderCatalog: Sendable {
    /// Fails for a signature that isn't one.
    func add(_ song: UUID, signature: Data) throws
    /// The best one first, and each song once at most.
    func look(for sound: SoundWindow) async throws -> [Sighting]
}

/// ShazamKit with a catalog of our own. It runs on this Mac, needs no network and no permission, and isn't Shazam's catalog,
/// which `ShazamCatalog` asks.
nonisolated struct ShazamFinder: SongFinder {
    func signature(of recording: Recording) throws -> Data {
        let generator = SHSignatureGenerator()
        // Piece by piece, or it would be in memory once more.
        let piece = 10.0
        var position = 0.0
        while let window = recording.window(from: position, piece) {
            try Task.checkCancellation()
            try generator.append(window.buffer(), at: nil)
            position += piece
        }
        return generator.signature().dataRepresentation
    }

    func catalog() -> any FinderCatalog { Catalog() }

    /// Swift can't see that this is safe: one task fills it before anybody else has it, and then it stays as it is.
    private final class Catalog: FinderCatalog, @unchecked Sendable {
        private let songs = SHCustomCatalog()
        private var isEmpty = true
        /// The first question has the session make an index of all the songs, which takes half a second for a thousand of
        /// them, and every later one a few milliseconds. So there is one session for all questions. Nobody says whether it
        /// can take two at once, so each waits for the one before.
        private let session = Mutex<(session: SHSession, last: Task<SHSession.Result, Never>)?>(nil)

        func add(_ song: UUID, signature: Data) throws {
            // It has to have some name. This one is random too.
            try songs.addReferenceSignature(
                SHSignature(dataRepresentation: signature),
                representing: [SHMediaItem(properties: [.title: song.uuidString])])
            isEmpty = false
        }

        func look(for sound: SoundWindow) async throws -> [Sighting] {
            // A session with an empty catalog raises an exception, and nobody can catch that.
            guard !isEmpty else { return [] }
            switch await ask(try ShazamCatalog.signature(of: sound)) {
            case .match(let match):
                return match.mediaItems.compactMap { item in
                    item.title.flatMap(UUID.init(uuidString:)).map {
                        Sighting(
                            song: $0, position: item.matchOffset + sound.end - sound.start, time: sound.end)
                    }
                }
            case .noMatch: return []
            case .error(let error, _): throw error
            }
        }

        private func ask(_ signature: SHSignature) async -> SHSession.Result {
            let answer = session.withLock { state in
                nonisolated(unsafe) let session = state?.session ?? SHSession(catalog: songs)
                let answer = Task { [last = state?.last] in
                    _ = await last?.value
                    return await session.result(from: signature)
                }
                state = (session, answer)
                return answer
            }
            return await answer.value
        }
    }
}

#endif
