#if PLAYER_INTEGRATION

import Foundation

/// Listens to the recording of a whole Track once, and makes of it what is kept.
///
/// Music Understanding can be wrong about a song. One of its analyses was 184 ms off from the first beat to the last. So
/// Readings of the same sound, which know nothing about the map, have to agree with it.
nonisolated struct SongLearner: Sendable {
    /// So many of them have to, before a second one doesn't. One in a while is wrong itself.
    private static let agreeing = 3
    /// The places that are asked about, as parts of the song, and how long each of them is in seconds. In a break without
    /// drums there may be nothing to compare.
    private static let places = [0.3, 0.55, 0.8, 0.2, 0.45, 0.7]
    private static let window = Double(SongSound.capacity) / SongSound.rate

    var analyze: @Sendable (Recording) async throws -> SongAnalysis = {
        try await MusicUnderstandingAnalyst().analyze($0.play())
    }
    var reader: any SoundReader = MusicUnderstandingReader()
    var finder: any SongFinder = ShazamFinder()

    /// Nil if there is no map to be had, if the Readings are against it, or if somebody has cancelled the task or erased
    /// the recording.
    @concurrent
    func learn(_ recording: Recording) async -> LearnedSong? {
        let length = recording.length
        guard length > 0, let analysis = try? await analyze(recording), !Task.isCancelled,
            let levels = try? SongMapper.levels(of: recording.play()),
            // It also hears beats in silence.
            levels.loudness(from: 0, to: length) > Energy.silence,
            let map = SongMapper.map(of: analysis, levels: levels, length: length),
            await isRight(map, for: recording), !Task.isCancelled,
            let signature = try? finder.signature(of: recording),
            // Nothing is missing at the end, as there would be if it was erased halfway through.
            recording.length == length
        else { return nil }
        return LearnedSong(map: map, signature: signature)
    }

    private func isRight(_ map: SongMap, for recording: Recording) async -> Bool {
        var (fits, misses) = (0, 0)
        for place in Self.places {
            guard !Task.isCancelled,
                let window = recording.window(from: place * (map.length - Self.window), Self.window),
                let reading = try? await reader.read(window)
            else { continue }
            var song = KnownSong(map, number: 0, at: SongPlace(position: 0, time: 0), repeats: false)
            switch song.hold(reading.beats, clockFits: true) {
            case .fits: fits += 1
            case .misses: misses += 1
            case nil: break
            }
            if fits == Self.agreeing { return true }
            if misses > 1 { return false }
        }
        return false
    }
}

#endif
