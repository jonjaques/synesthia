import AVFoundation
import ImageIO

/// What a file says about itself: who made it and what it is called, and its cover. For the pod, where a file would
/// otherwise go by the name that somebody has given it on their disk.
nonisolated struct FileTags: Sendable {
    var title = ""
    var artist = ""
    var album = ""
    var cover: CGImage?

    /// Covers are shown small, and there are some of 3,000 pixels.
    private static let largestCover = 512

    /// Nothing in here plays or decodes any sound, so it needs no audio device. A file without tags has none, and so
    /// has one that can't be read.
    @concurrent static func read(_ url: URL) async -> FileTags {
        var tags = FileTags()
        guard let items = try? await AVURLAsset(url: url).load(.commonMetadata) else { return tags }
        func text(_ key: AVMetadataIdentifier) async -> String {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: key).first,
                let text = try? await item.load(.stringValue)
            else { return "" }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        tags.title = await text(.commonIdentifierTitle)
        tags.artist = await text(.commonIdentifierArtist)
        tags.album = await text(.commonIdentifierAlbumName)
        let artwork = AVMetadataItem.metadataItems(
            from: items, filteredByIdentifier: .commonIdentifierArtwork)
        if let data = try? await artwork.first?.load(.dataValue) { tags.cover = cover(from: data) }
        return tags
    }

    private static func cover(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: largestCover,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
