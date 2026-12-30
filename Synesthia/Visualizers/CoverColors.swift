import CoreGraphics
import simd

/// Four colors to stand for a cover, in the order in which the palette Cover runs through
/// them and back to the first. Like every palette they are meant for the screen as they
/// are, with red, green and blue from 0 to 1 in sRGB.
nonisolated struct CoverColors: Equatable, Sendable {
    private var colors: [SIMD3<Float>]

    init(_ first: SIMD3<Float>, _ second: SIMD3<Float>, _ third: SIMD3<Float>, _ fourth: SIMD3<Float>) {
        colors = [first, second, third, fourth]
    }

    subscript(index: Int) -> SIMD3<Float> { colors[index] }

    /// The way from one cover to the next, `t` from 0 to 1.
    func mixed(with other: CoverColors, _ t: Float) -> CoverColors {
        func mix(_ index: Int) -> SIMD3<Float> { simd_mix(self[index], other[index], SIMD3(repeating: t)) }
        return CoverColors(mix(0), mix(1), mix(2), mix(3))
    }
}

// MARK: - From a picture

/// How the colors are found. All of it happens in OKLab, where the same distance looks
/// equally far for any two colors and a color can get lighter without changing its hue.
///
/// 1. The cover is drawn very small, and its pixels gather around twelve centers.
/// 2. Four of those are picked, one at a time: large, colorful, and unlike the ones that
///    are there already. A small red title on a blue cover counts, and a second blue
///    hardly does.
/// 3. The dark ones get light enough to be seen on black, and keep their hue. A cover that
///    has only one or two colors gets lighter and darker ones of the same, so that a palette
///    always has somewhere to go.
/// 4. Of the three ways around four colors the shortest is taken, so that neighbors are
///    alike and the gradient passes through as little gray as possible.
///
/// There is no chance in any of it, so a cover always gets the same colors. That is also
/// why this isn't the usual k-means with random centers.
nonisolated extension CoverColors {
    /// Pixels along each side of the small picture.
    private static let side = 40
    private static let centers = 12
    /// The lightest and the darkest that a color may be on black, in OKLab's lightness.
    static let lightness: ClosedRange<Float> = 0.52...0.9

    /// Nil only if there is nothing in the picture, or no memory to draw it in.
    ///
    /// Takes a few milliseconds, most of them to decode the file, so not on the main
    /// thread.
    init?(of image: CGImage) {
        guard let pixels = Self.pixels(of: image), !pixels.isEmpty else { return nil }
        let groups = Self.groups(of: pixels)
        self = Self.ordered(Self.filled(Self.picked(from: groups).map(Self.readable)))
    }

    /// The colors of the small picture. Transparent pixels show nothing.
    private static func pixels(of image: CGImage) -> [SIMD3<Float>]? {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let bytes = data.bindMemory(to: SIMD4<UInt8>.self, capacity: side * side)
        return (0..<(side * side)).compactMap { index in
            let pixel = SIMD4<Float>(bytes[index])
            guard pixel.w > 127 else { return nil }
            return OKLab.from(sRGB: SIMD3(pixel.x, pixel.y, pixel.z) / pixel.w)
        }
    }

    /// Some pixels that look alike.
    private struct Group {
        var color: SIMD3<Float>
        /// Of all pixels.
        var share: Float
    }

    private static func groups(of pixels: [SIMD3<Float>]) -> [Group] {
        // Each center is the pixel that is farthest from all before it, starting at the average.
        var middles = [pixels.reduce(SIMD3(repeating: 0), +) / Float(pixels.count)]
        var distances = pixels.map { simd_distance_squared($0, middles[0]) }
        while middles.count < centers, let far = distances.indices.max(by: { distances[$0] < distances[$1] }),
            distances[far] > 0.0004
        {
            middles.append(pixels[far])
            for index in pixels.indices {
                distances[index] = min(distances[index], simd_distance_squared(pixels[index], pixels[far]))
            }
        }
        var counts = [Float](repeating: 0, count: middles.count)
        for _ in 0..<10 {
            var sums = [SIMD3<Float>](repeating: SIMD3(repeating: 0), count: middles.count)
            counts = [Float](repeating: 0, count: middles.count)
            for pixel in pixels {
                let nearest = middles.indices.min {
                    simd_distance_squared(middles[$0], pixel) < simd_distance_squared(middles[$1], pixel)
                }!
                sums[nearest] += pixel
                counts[nearest] += 1
            }
            for index in middles.indices where counts[index] > 0 {
                middles[index] = sums[index] / counts[index]
            }
        }
        return zip(middles, counts).filter { $1 > 0 }.map {
            Group(color: $0, share: $1 / Float(pixels.count))
        }
    }

    private static func picked(from groups: [Group]) -> [SIMD3<Float>] {
        var picked: [SIMD3<Float>] = []
        while picked.count < 4 {
            func score(_ group: Group) -> Float {
                // The root, or the background would win every time. What is nearly black says
                // little about the cover, whatever hue it has.
                let weight =
                    group.share.squareRoot() * (0.15 + OKLab.chroma(group.color) / 0.2)
                    * simd_smoothstep(0.1, 0.35, group.color.x)
                let nearest = picked.map { difference($0, readable(group.color)) }.min() ?? 1
                return weight * simd_smoothstep(0.04, 0.22, nearest)
            }
            // The first of equals, so that no order of a set or a sort has a say in it.
            var best: (color: SIMD3<Float>, score: Float)?
            for group in groups where group.share > 0.004 {
                let score = score(group)
                if score > max(best?.score ?? 0, 0.002) { best = (readable(group.color), score) }
            }
            guard let best else { break }
            picked.append(best.color)
        }
        return picked
    }

    /// How different two colors are once both are light enough. Hue counts for more than
    /// lightness.
    private static func difference(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        simd_length((a - b) * SIMD3(0.5, 1, 1))
    }

    /// The same hue, light enough to be seen on black, and a little stronger than it was.
    ///
    /// Only what is too dark gets any lighter. Lifting all of them, so that a dark blue ended up
    /// darker than a pale one, made pink of every red.
    private static func readable(_ color: SIMD3<Float>) -> SIMD3<Float> {
        let light = simd_clamp(color.x, lightness.lowerBound, lightness.upperBound)
        let chroma = OKLab.chroma(color)
        guard chroma > 0.02 else { return SIMD3(light, color.y, color.z) }
        // A dark color has little chroma however strong it looks, so it grows with the light.
        let wanted = min(1.25 * chroma * max(light / max(color.x, 0.2), 1), max(chroma, 0.22))
        return SIMD3(light, color.y * wanted / chroma, color.z * wanted / chroma)
    }

    /// Four, whatever there is. What is missing is a lighter or a darker one of what is there.
    private static func filled(_ colors: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var colors = colors
        // A black cover. Grays stand out from black, and nothing else would be true to it.
        if colors.isEmpty { colors = [SIMD3(0.6, 0, 0)] }
        let found = colors.count
        var next = 0
        while colors.count < 4 {
            let base = colors[next % found]
            let steps: [Float] = base.x > 0.72 ? [-0.18, -0.3, -0.1] : [0.18, 0.3, 0.1]
            let light = simd_clamp(
                base.x + steps[(next / found) % 3], lightness.lowerBound, lightness.upperBound)
            // The lighter it gets, the paler. Otherwise it would leave what a screen can show.
            colors.append(SIMD3(light, base.y * 0.85, base.z * 0.85))
            next += 1
        }
        return colors
    }

    /// Around in the shortest way, beginning with the color that was picked first and
    /// going on to the nearer one of its neighbors.
    private static func ordered(_ colors: [SIMD3<Float>]) -> CoverColors {
        func way(_ order: [Int]) -> Float {
            (0..<4).reduce(0) { $0 + simd_distance(colors[order[$1]], colors[order[($1 + 1) % 4]]) }
        }
        var best = [0, 1, 2, 3]
        for order in [[0, 1, 3, 2], [0, 2, 1, 3]] where way(order) < way(best) - 0.0001 { best = order }
        if simd_distance(colors[0], colors[best[3]]) < simd_distance(colors[0], colors[best[1]]) - 0.0001 {
            best = [best[0], best[3], best[2], best[1]]
        }
        let screen = best.map { OKLab.sRGB(from: colors[$0]) }
        return CoverColors(screen[0], screen[1], screen[2], screen[3])
    }
}

/// OKLab (Björn Ottosson): lightness, then two axes for the color.
nonisolated enum OKLab {
    static func chroma(_ color: SIMD3<Float>) -> Float { simd_length(SIMD2(color.y, color.z)) }

    static func from(sRGB color: SIMD3<Float>) -> SIMD3<Float> {
        let c = linear(color)
        let cones = SIMD3(
            simd_dot(c, [0.4122214708, 0.5363325363, 0.0514459929]),
            simd_dot(c, [0.2119034982, 0.6806995451, 0.1073969566]),
            simd_dot(c, [0.0883024619, 0.2817188376, 0.6299787005]))
        let root = SIMD3(cbrt(cones.x), cbrt(cones.y), cbrt(cones.z))
        return SIMD3(
            simd_dot(root, [0.2104542553, 0.7936177850, -0.0040720468]),
            simd_dot(root, [1.9779984951, -2.4285922050, 0.4505937099]),
            simd_dot(root, [0.0259040371, 0.7827717662, -0.8086757660]))
    }

    /// A color that a screen can't show gets paler until it can. Cutting off its channels
    /// would change the hue.
    static func sRGB(from lab: SIMD3<Float>) -> SIMD3<Float> {
        var (low, high): (Float, Float) = (0, 1)
        if isInside(linearRGB(lab)) { low = 1 }
        while low < 1, high - low > 0.002 {
            let middle = (low + high) / 2
            if isInside(linearRGB(SIMD3(lab.x, lab.y * middle, lab.z * middle))) {
                low = middle
            } else {
                high = middle
            }
        }
        let c = linearRGB(SIMD3(lab.x, lab.y * low, lab.z * low))
        return encoded(simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1)))
    }

    private static func isInside(_ c: SIMD3<Float>) -> Bool { c.min() >= -0.0005 && c.max() <= 1.0005 }

    private static func linearRGB(_ lab: SIMD3<Float>) -> SIMD3<Float> {
        let root = SIMD3(
            simd_dot(lab, [1, 0.3963377774, 0.2158037573]),
            simd_dot(lab, [1, -0.1055613458, -0.0638541728]),
            simd_dot(lab, [1, -0.0894841775, -1.2914855480]))
        let cones = root * root * root
        return SIMD3(
            simd_dot(cones, [4.0767416621, -3.3077115913, 0.2309699292]),
            simd_dot(cones, [-1.2684380046, 2.6097574011, -0.3413193965]),
            simd_dot(cones, [-0.0041960863, -0.7034186147, 1.7076147010]))
    }

    /// How much light a color of the screen is, and the color for so much light.
    static func linear(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(linear(c.x), linear(c.y), linear(c.z))
    }

    private static func linear(_ x: Float) -> Float {
        x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    static func encoded(_ c: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(encoded(c.x), encoded(c.y), encoded(c.z))
    }

    private static func encoded(_ x: Float) -> Float {
        x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055
    }
}
