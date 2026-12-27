import AVFoundation
import AppKit
import Testing

@testable import Synesthia

/// What a file says about itself, for the pod.
struct FileTagsTests {
    /// `house` with these tags, copied without decoding it.
    private func file(_ tags: [AVMetadataIdentifier: any NSCopying & NSObjectProtocol]) async throws -> URL {
        let target = FileManager.default.temporaryDirectory.appending(path: "\(UUID()).m4a")
        let export = try #require(
            AVAssetExportSession(
                asset: AVURLAsset(url: TestSong(name: "house").file()),
                presetName: AVAssetExportPresetPassthrough))
        export.metadata = tags.map { identifier, value in
            let item = AVMutableMetadataItem()
            (item.identifier, item.value) = (identifier, value)
            return item
        }
        try await export.export(to: target, as: .m4a)
        return target
    }

    /// A red square of 1,200 pixels.
    private var cover: NSData {
        get throws {
            let context = try #require(
                CGContext(
                    data: nil, width: 1_200, height: 1_200, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            context.fill([CGRect(x: 0, y: 0, width: 1_200, height: 1_200)])
            let picture = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
            return try #require(picture.representation(using: .png, properties: [:])) as NSData
        }
    }

    @Test func theNameAndTheCoverOfTheSongAreShown() async throws {
        let file = try await file([
            .iTunesMetadataSongName: " The Song " as NSString, .iTunesMetadataArtist: "Somebody" as NSString,
            .iTunesMetadataAlbum: "The Album" as NSString, .iTunesMetadataCoverArt: try cover,
        ])
        defer { try? FileManager.default.removeItem(at: file) }
        let tags = await FileTags.read(file)
        #expect(tags.title == "The Song" && tags.artist == "Somebody" && tags.album == "The Album")
        // It is shown small.
        let cover = try #require(tags.cover)
        #expect(cover.width == 512 && cover.height == 512)
    }

    /// Then the pod has the name of the file.
    @Test func aFileWithoutTagsHasNone() async throws {
        for file in try [TestSong(name: "house").file(), URL(filePath: "/nowhere/gone.mp3")] {
            let tags = await FileTags.read(file)
            #expect(tags.title.isEmpty && tags.artist.isEmpty && tags.album.isEmpty && tags.cover == nil)
        }
    }
}
