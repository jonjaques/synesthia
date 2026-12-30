import ImageIO
import SwiftUI

/// The pictures of the visualizers, as they come with the app: 640 × 400, named after their visualizer.
///
/// They are decoded off the main thread, and no larger than they are shown, so that opening the gallery costs the
/// canvas no frame. What is in here can be shown at once, for as long as macOS lets it stay.
final class Thumbnails {
    static let shared = Thumbnails()

    /// `NSCache` wants an object for a key.
    private final class Entry { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private let cache = NSCache<NSString, Entry>()

    init() { cache.totalCostLimit = 32 << 20 }

    /// The sizes that are kept, in pixels across. A window that somebody drags larger would need another one for every
    /// step of the pointer otherwise.
    nonisolated static let widths = [128, 256, 384, 512, 640]

    nonisolated static func width(for points: Double, scale: Double) -> Int {
        let pixels = Int((points * scale).rounded(.up))
        return widths.first { $0 >= pixels } ?? 640
    }

    func cached(_ id: String, width: Int) -> CGImage? {
        cache.object(forKey: "\(id) \(width)" as NSString)?.image
    }

    /// Nil if the app brings none for this visualizer.
    func image(_ id: String, width: Int) async -> CGImage? {
        if let image = cached(id, width: width) { return image }
        guard let url = Bundle.main.url(forResource: id, withExtension: "jpg"),
            let image = await Self.decode(url, width: width)
        else { return nil }
        cache.setObject(
            Entry(image), forKey: "\(id) \(width)" as NSString, cost: image.bytesPerRow * image.height)
        return image
    }

    @concurrent private nonisolated static func decode(_ url: URL, width: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Without the last one Core Animation would decode it on the main thread, when it is first drawn.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: width,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

/// The picture of a visualizer. Until it is there, and for a plugin without one, the colors that it starts with.
struct Thumbnail: View {
    let descriptor: VisualizerDescriptor
    /// How wide it is shown, in points.
    let width: CGFloat
    private let thumbnails = Thumbnails.shared
    @Environment(\.displayScale) private var scale
    @State private var loaded: (key: String, image: CGImage)?

    init(descriptor: VisualizerDescriptor, width: CGFloat) {
        (self.descriptor, self.width) = (descriptor, width)
    }

    var body: some View {
        let pixels = Thumbnails.width(for: width, scale: scale)
        let key = "\(descriptor.id) \(pixels)"
        let image =
            thumbnails.cached(descriptor.id, width: pixels)
            ?? loaded.flatMap { $0.key == key ? $0.image : nil }

        // The picture fills whatever frame it gets and asks for none.
        Color.clear
            .overlay {
                if let image {
                    Image(decorative: image, scale: scale)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    LinearGradient(
                        colors: descriptor.swatch(for: descriptor.palette, cover: nil).stops,
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    .opacity(0.5)
                }
            }
            .clipped()
            .task(id: key) {
                guard thumbnails.cached(descriptor.id, width: pixels) == nil,
                    let image = await thumbnails.image(descriptor.id, width: pixels)
                else { return }
                loaded = (key, image)
            }
    }
}
