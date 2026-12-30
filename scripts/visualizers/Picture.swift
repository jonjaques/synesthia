import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture in memory, in sRGB and without transparency.
nonisolated struct Picture: @unchecked Sendable {
    let image: CGImage
    var width: Int { image.width }
    var height: Int { image.height }

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let layout =
        CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    /// From BGRA bytes, as `Stage.picture` gives them.
    init(_ bytes: [UInt8], width: Int, height: Int) {
        image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: Self.space, bitmapInfo: CGBitmapInfo(rawValue: Self.layout),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: true,
            intent: .defaultIntent)!
    }

    init?(contentsOf url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return nil }
        self.image = image
    }

    private init(_ image: CGImage) { self.image = image }

    /// Draws a picture. The origin is at the bottom left.
    static func drawn(_ width: Int, _ height: Int, _ body: (CGContext) -> Void) -> Picture {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space,
            bitmapInfo: layout)!
        context.interpolationQuality = .high
        body(context)
        return Picture(context.makeImage()!)
    }

    func scaled(to width: Int, _ height: Int) -> Picture {
        Picture.drawn(width, height) {
            $0.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    /// As BGRA bytes, from the top left.
    var bytes: [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes {
            let context = CGContext(
                data: $0.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: Self.space, bitmapInfo: Self.layout)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    /// Without loss as a PNG, or as a JPEG.
    func write(to url: URL, quality: Double? = nil) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let type = quality == nil ? UTType.png : .jpeg
        let options = quality.map { [kCGImageDestinationLossyCompressionQuality: $0] as CFDictionary }
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)
        else { throw Complaint("Can't write \(url.path).") }
        CGImageDestinationAddImage(file, image, options)
        guard CGImageDestinationFinalize(file) else { throw Complaint("Can't write \(url.path).") }
    }

    /// Lays out pictures in rows, each with its name under it and scaled to fit.
    static func sheet(_ title: String, _ cells: [(name: String, picture: Picture)], columns: Int) -> Picture {
        let (width, height, gap, line) = (640, 400, 16, 34)
        let rows = (cells.count + columns - 1) / columns
        let size = (
            width: columns * (width + gap) + gap, height: line + gap + rows * (height + line + gap)
        )
        return drawn(size.width, size.height) { context in
            context.setFillColor(gray: 0.13, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            write(title, at: CGPoint(x: gap, y: size.height - line), size: 24, in: context)
            for (index, cell) in cells.enumerated() {
                let x = gap + index % columns * (width + gap)
                let y = size.height - line - (index / columns + 1) * (height + line + gap)
                let scale = min(
                    CGFloat(width) / CGFloat(cell.picture.width),
                    CGFloat(height) / CGFloat(cell.picture.height))
                let shown = CGSize(
                    width: CGFloat(cell.picture.width) * scale, height: CGFloat(cell.picture.height) * scale)
                // A thin frame, so that one can see where a dark picture ends.
                let frame = CGRect(
                    x: CGFloat(x) + (CGFloat(width) - shown.width) / 2,
                    y: CGFloat(y + line) + (CGFloat(height) - shown.height) / 2, width: shown.width,
                    height: shown.height)
                context.draw(cell.picture.image, in: frame)
                context.setStrokeColor(gray: 0.4, alpha: 1)
                context.stroke(frame.insetBy(dx: -1, dy: -1))
                write(cell.name, at: CGPoint(x: x, y: y + 8), size: 20, in: context)
            }
        }
    }

    /// Where something flashes: the picture in the middle of its worst second, with a frame around every patch
    /// that turned often in it. Yellow is five or six turns, which is still allowed, and red is more.
    static func flashes(_ worst: FlashMeter.Worst) -> Picture {
        let (columns, rows) = (worst.frameColumns, worst.frame.count / worst.frameColumns)
        let bytes = worst.frame.flatMap { color -> [UInt8] in
            // The curve of sRGB, near enough for looking at.
            let shown = [color.z, color.y, color.x].map { UInt8(255 * powf(min(max($0, 0), 1), 1 / 2.2)) }
            return shown + [255]
        }
        return drawn(640, 400) { context in
            context.draw(
                Picture(bytes, width: columns, height: rows).image,
                in: CGRect(x: 0, y: 0, width: 640, height: 400))
            let side = CGFloat(640 / worst.columns)
            for (patch, turns) in worst.turns.enumerated() where turns > 4 {
                let row = worst.turns.count / worst.columns - 1 - patch / worst.columns
                let box = CGRect(
                    x: CGFloat(patch % worst.columns) * side, y: CGFloat(row) * side, width: side,
                    height: side)
                context.setStrokeColor(red: 1, green: turns > 6 ? 0.1 : 0.85, blue: 0, alpha: 1)
                context.setLineWidth(2)
                context.stroke(box.insetBy(dx: 2, dy: 2))
            }
        }
    }

    private static func write(_ text: String, at point: CGPoint, size: CGFloat, in context: CGContext) {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateUIFontForLanguage(.system, size, nil)!,
            kCTForegroundColorAttributeName: CGColor(gray: 0.95, alpha: 1),
        ]
        let string = CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary)!
        context.textPosition = point
        CTLineDraw(CTLineCreateWithAttributedString(string), context)
    }

    /// The largest difference in any pixel and channel, and how many pixels are off by more than `allowed`.
    func difference(from other: Picture) -> (largest: Int, pixels: Int)? {
        guard width == other.width, height == other.height else { return nil }
        var (largest, pixels) = (0, 0)
        let (mine, theirs) = (bytes, other.bytes)
        for pixel in stride(from: 0, to: mine.count, by: 4) {
            var off = 0
            for channel in pixel..<pixel + 3 {
                off = max(off, abs(Int(mine[channel]) - Int(theirs[channel])))
            }
            largest = max(largest, off)
            if off > Difference.allowed { pixels += 1 }
        }
        return (largest, pixels)
    }
}
