// Only local builds ask Shazam, so this isn't in an app that ships at all, and ShazamKit is linked by no other.
// docs/adr/0005-player-integration-in-local-builds.md says why.
#if PLAYER_INTEGRATION

import AVFAudio
import ShazamKit

/// What Shazam calls a song.
nonisolated struct SongName: Equatable, Sendable {
    var title: String
    var artist: String
    /// Its page in Apple Music. Apple wants a link to it from wherever the name is shown.
    var page: URL?
}

/// Whoever knows songs by their sound. The tests have one that knows what they want it to.
nonisolated protocol SongCatalog: Sendable {
    /// The longest piece of sound that can be asked about, in seconds.
    var longest: Double { get }
    /// Nil when it doesn't know the song.
    func name(of sound: SoundWindow) async throws -> SongName?
}

/// Asks Shazam's catalog, which is with Apple.
///
/// The sound stays on this Mac. What goes out is the signature that ShazamKit makes of it, about 2 KB for twelve
/// seconds, and no sound can be made from that. Nothing here stores it, and it isn't added to anybody's Shazam library.
///
/// Apple only answers apps whose App ID has ShazamKit ticked (see docs/macos-integration.md). For the others, as
/// without a network, every question ends in an error.
nonisolated struct ShazamCatalog: SongCatalog {
    /// A session without a catalog of its own asks Shazam's. The tests have one with a catalog on this Mac.
    var makeSession: @Sendable () -> SHSession = { SHSession() }

    /// It refuses a question that is longer, by however little.
    var longest: Double { makeSession().catalog.maximumQuerySignatureDuration }

    /// Every question is a session of its own, because there is one every half minute at most.
    func name(of sound: SoundWindow) async throws -> SongName? {
        let signature = try Self.signature(of: sound)
        switch await makeSession().result(from: signature) {
        case .match(let match): return match.mediaItems.lazy.compactMap(Self.name).first
        case .noMatch: return nil
        case .error(let error, _): throw error
        }
    }

    static func signature(of sound: SoundWindow) throws -> SHSignature {
        let generator = SHSignatureGenerator()
        try generator.append(sound.buffer(), at: nil)
        return generator.signature()
    }

    private static func name(of item: SHMediaItem) -> SongName? {
        guard let title = item.title, !title.isEmpty else { return nil }
        return SongName(title: title, artist: item.artist ?? "", page: item.appleMusicURL)
    }
}

nonisolated extension SoundWindow {
    /// As ShazamKit wants it.
    func buffer() throws -> AVAudioPCMBuffer {
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: SongSound.rate, channels: 1, interleaved: true),
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        else { throw SHError(.invalidAudioFormat) }
        buffer.int16ChannelData![0].update(from: samples, count: samples.count)
        buffer.frameLength = AVAudioFrameCount(samples.count)
        return buffer
    }
}

#endif
