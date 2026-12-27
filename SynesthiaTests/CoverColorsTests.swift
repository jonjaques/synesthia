import AppKit
import Testing
import simd

@testable import Synesthia

/// Tests for how a cover becomes four colors. Whether they are the ones that somebody would have picked is a matter of
/// looking, but not whether they are the cover's at all, can be seen on black, and are the same tomorrow.
@MainActor
struct CoverColorsTests {
    // MARK: - Made-up covers

    private static func cover(_ side: Int = 300, _ draw: (CGContext, CGFloat) -> Void) throws -> CGImage {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context, CGFloat(side))
        return try #require(context.makeImage())
    }

    private static func color(_ c: SIMD3<Float>) -> CGColor {
        CGColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
    }

    private static func plain(_ c: SIMD3<Float>, _ side: Int = 300) throws -> CGImage {
        try cover(side) { context, side in
            context.setFillColor(color(c))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    /// One color, and a bar of another across the lower part of it.
    private static func titled(_ background: SIMD3<Float>, _ title: SIMD3<Float>) throws -> CGImage {
        try cover { context, side in
            context.setFillColor(color(background))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            context.setFillColor(color(title))
            context.fill(CGRect(x: 0.3 * side, y: 0.1 * side, width: 0.4 * side, height: 0.08 * side))
        }
    }

    /// Something like a photo: an evening sky over dark hills, with a sun in it and the grain of a film.
    private static func photo(_ side: Int = 300) throws -> CGImage {
        try cover(side) { context, side in
            for row in 0..<Int(side) {
                let height = Float(row) / Float(side)
                let sky = simd_mix(SIMD3(0.95, 0.45, 0.2), SIMD3(0.2, 0.25, 0.6), SIMD3(repeating: height))
                let ground = SIMD3<Float>(0.06, 0.09, 0.05)
                context.setFillColor(color(height < 0.3 ? ground : sky))
                context.fill(CGRect(x: 0, y: CGFloat(row), width: side, height: 1))
            }
            context.setFillColor(color([1, 0.9, 0.5]))
            context.fillEllipse(
                in: CGRect(x: 0.4 * side, y: 0.35 * side, width: 0.12 * side, height: 0.12 * side))
            var dice: UInt64 = 7
            for _ in 0..<Int(side * side / 20) {
                dice = dice &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let (x, y) = (CGFloat(dice >> 40 & 0xfff) / 4096, CGFloat(dice >> 52) / 4096)
                context.setFillColor(CGColor(gray: dice & 0x1_0000_0000 == 0 ? 0 : 1, alpha: 0.12))
                context.fill(CGRect(x: x * side, y: y * side, width: side / 300, height: side / 300))
            }
        }
    }

    private static func all() throws -> [(name: String, cover: CGImage)] {
        [
            ("red", try plain([0.75, 0.1, 0.12])), ("navy", try plain([0.04, 0.06, 0.25])),
            ("black", try plain([0, 0, 0])), ("white", try plain([1, 1, 1])),
            ("black and white", try titled([0, 0, 0], [1, 1, 1])),
            ("blue with a red title", try titled([0.1, 0.25, 0.6], [0.9, 0.1, 0.1])),
            ("yellow and black", try titled([1, 0.86, 0], [0, 0, 0])),
            ("pastel", try titled([0.98, 0.85, 0.88], [0.85, 0.9, 0.98])), ("photo", try photo()),
        ]
    }

    private func lab(_ cover: CGImage) throws -> [SIMD3<Float>] {
        let colors = try #require(CoverColors(of: cover))
        return (0..<4).map { OKLab.from(sRGB: colors[$0]) }
    }

    /// Around the wheel, from 0 to 2π. Red is about 0.5, yellow 1.9, blue 4.6 and purple 5.6.
    private func hue(_ lab: SIMD3<Float>) -> Float {
        let angle = atan2(lab.z, lab.y)
        return angle < 0 ? angle + 2 * .pi : angle
    }

    private func distance(_ one: Float, _ other: Float) -> Float {
        abs((one - other).remainder(dividingBy: 2 * .pi))
    }

    // MARK: - Whose colors they are

    /// A cover in a single color is still a palette: the same hue, lighter and darker.
    @Test(
        arguments: [[0.75, 0.1, 0.12], [0.04, 0.06, 0.25], [1, 0.86, 0], [0.1, 0.5, 0.3]] as [SIMD3<Float>])
    func oneColorStaysThatColor(color: SIMD3<Float>) throws {
        let colors = try lab(Self.plain(color))
        for one in colors {
            #expect(OKLab.chroma(one) > 0.05)
            #expect(distance(hue(one), hue(OKLab.from(sRGB: color))) < 0.2)
        }
        let light = colors.map(\.x)
        #expect(light.max()! - light.min()! > 0.15)
    }

    /// No color where there was none. The two grays of a JPEG are never quite gray.
    @Test func blackAndWhiteStaysGray() throws {
        for cover in [
            try Self.plain([0, 0, 0]), try Self.plain([1, 1, 1]), try Self.titled([0, 0, 0], [1, 1, 1]),
            try Self.titled([0.9, 0.9, 0.9], [0.2, 0.2, 0.2]),
        ] {
            let colors = try lab(cover)
            #expect(colors.allSatisfy { OKLab.chroma($0) < 0.01 })
            let light = colors.map(\.x)
            #expect(light.max()! - light.min()! > 0.15)
        }
    }

    @Test func aPhotoGivesTheColorsThatAreInIt() throws {
        let hues = try lab(Self.photo()).filter { OKLab.chroma($0) > 0.05 }.map(hue)
        #expect(hues.contains { distance($0, 0.8) < 0.4 }, "no orange")
        #expect(hues.contains { distance($0, 4.7) < 0.4 }, "no blue")
    }

    /// Three percent of the picture, and what everybody would remember of it.
    @Test func aSmallTitleCounts() throws {
        let hues = try lab(Self.titled([0.1, 0.25, 0.6], [0.9, 0.1, 0.1])).map(hue)
        #expect(hues.contains { distance($0, 0.5) < 0.2 }, "no red")
        #expect(hues.contains { distance($0, 4.6) < 0.3 }, "no blue")
    }

    // MARK: - What a visualizer needs of them

    /// Most of a canvas is black, and the colors are light on it. The gradient has to be seen between the four as well,
    /// and may leave what a screen can show only by a little, or it would lose its shades there.
    @Test func everythingOnTheWayAroundCanBeSeenOnBlack() throws {
        for (name, cover) in try Self.all() {
            let colors = try #require(CoverColors(of: cover))
            for index in 0..<4 {
                let light = OKLab.from(sRGB: colors[index]).x
                #expect(light > CoverColors.lightness.lowerBound - 0.01, "\(name)")
                #expect(light < CoverColors.lightness.upperBound + 0.01, "\(name)")
            }
            let wave = PaletteWave.through(colors)
            for step in 0..<100 {
                let color = wave.color(Float(step) / 100)
                #expect(color.min() > -0.15 && color.max() < 1.15, "\(name)")
                let shown = simd_clamp(color, SIMD3(repeating: 0), SIMD3(repeating: 1))
                #expect(OKLab.from(sRGB: shown).x > 0.4, "\(name)")
            }
            #expect(simd_distance(wave.color(0), wave.color(1)) < 1e-5)
        }
    }

    /// The four go around the short way. Any other order would cross the gray in the middle more often.
    @Test func neighborsAreAlike() throws {
        for (name, cover) in try Self.all() {
            let c = try lab(cover)
            func way(_ order: [Int]) -> Float {
                (0..<4).reduce(0) { $0 + simd_distance(c[order[$1]], c[order[($1 + 1) % 4]]) }
            }
            // The colors have been fitted to the screen since, so nearly is enough.
            #expect(way([0, 1, 2, 3]) < min(way([0, 1, 3, 2]), way([0, 2, 1, 3])) + 0.03, "\(name)")
        }
    }

    /// The same song looks the same next time, and also when its cover comes from the other Player in another size.
    @Test func theSameCoverHasTheSameColors() throws {
        for (name, cover) in try Self.all() {
            #expect(CoverColors(of: cover) == CoverColors(of: cover), "\(name)")
        }
        let (large, small) = (try lab(Self.photo(640)), try lab(Self.photo(300)))
        for (one, other) in zip(large, small) { #expect(simd_distance(one, other) < 0.06) }
    }

    @Test func aPictureOfNothingHasNoColors() throws {
        #expect(CoverColors(of: try Self.cover { _, _ in }) == nil)
    }

    // MARK: - The one that is showing

    private func settle(_ reader: CoverReader, until condition: (CoverColors?) -> Bool) async {
        for _ in 0..<2_000 where !condition(reader.colors) { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func theReaderKeepsUpWithTheCover() async throws {
        let covers = [try Self.plain([0.75, 0.1, 0.12]), try Self.photo()].map {
            NSImage(cgImage: $0, size: .zero)
        }
        let expected = try [Self.plain([0.75, 0.1, 0.12]), Self.photo()].map {
            try #require(CoverColors(of: $0))
        }
        let reader = CoverReader()
        reader.look(at: nil, now: 0)
        #expect(reader.colors == nil)
        for (cover, expected) in zip(covers, expected) {
            reader.look(at: cover, now: 1)
            await settle(reader) { $0 == expected }
            #expect(reader.colors == expected)
        }
        // Somebody skips two songs, and only the last cover counts.
        reader.look(at: covers[0], now: 2)
        reader.look(at: covers[1], now: 2)
        try await Task.sleep(for: .milliseconds(100))
        await settle(reader) { $0 == expected[1] }
        #expect(reader.colors == expected[1])
    }

    /// Between two songs there is no cover for a moment. The colors stay, or the visualizer's default palette would
    /// flash up every time.
    @Test func theColorsStayUntilTheNextCoverCanBeThere() async throws {
        let reader = CoverReader()
        let cover = NSImage(cgImage: try Self.photo(), size: .zero)
        reader.look(at: cover, now: 10)
        await settle(reader) { $0 != nil }
        for time in stride(from: 11, to: 11 + CoverReader.patience - 0.1, by: 0.1) {
            reader.look(at: nil, now: time)
            #expect(reader.colors != nil)
        }
        reader.look(at: nil, now: 11 + CoverReader.patience)
        #expect(reader.colors == nil)
    }
}
