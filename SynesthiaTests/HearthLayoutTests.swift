import Testing

@testable import Synesthia

/// Tests for where the fireplace lands on a canvas. The bakes, the meshes that
/// read them and the flames all take their edges from `HearthLayout`, so an edge
/// that is a pixel off here is a seam in the picture.
@MainActor
@Suite(.takesTurns)
struct HearthLayoutTests {

    /// The usual sizes, the extremes a window can reach, and odd ones, which
    /// every live resize passes through.
    private let canvases = [
        (2880, 1800), (1440, 900), (640, 400), (6016, 3384), (800, 1400), (700, 1600), (2560, 720),
        (1441, 901), (641, 401), (3441, 1001), (1279, 803),
    ]

    // MARK: - The shader's half

    /// Hand-transcribed from `HearthLayout` in Holidays.metal, which asserts the
    /// same size.
    @Test func layoutMatchesTheShaderStruct() {
        #expect(MemoryLayout<HearthLayout.Shader>.size == 32)
        #expect(MemoryLayout<HearthLayout.Shader>.stride == 32)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.woodOrigin) == 0)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.halfWidth) == 8)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.floorY) == 12)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.shelfY) == 16)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.columns) == 20)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.hookSpacing) == 24)
        #expect(MemoryLayout<HearthLayout.Shader>.offset(of: \.bulbSpacing) == 28)
    }

    /// Hand-transcribed from `kHearthFloor`, `kHearthWoodTop` and `kHearthTop`.
    /// The wood's textures and the flames' reach up to these on this side, and
    /// the meshes that read them on the other.
    @Test func heightsMatchTheShaderConstants() {
        #expect(HearthLayout.floorLine == 0.155)
        #expect(HearthLayout.woodTop == 0.394)
        #expect(abs(HearthLayout.archTop - (0.600 + 0.090)) < 1e-6)
    }

    /// The same for the constants that cut the meshes up. A draw with fewer rows
    /// than the vertex function counts on leaves a gap at the end of its mesh.
    @Test func meshesMatchTheShaderConstants() {
        #expect(HearthLayout.wallRows == 17)
        #expect(HearthLayout.plasterRows == 8)
        #expect(HearthLayout.slabRows == 16)
        #expect(HearthLayout.boxColumns == 32)
        #expect(HearthLayout.boxRows == 8)
        #expect(HearthLayout.woodColumns == 64)
        #expect(HearthLayout.woodRows == 8)
        #expect(HearthLayout.stockingColumns == 4)
        #expect(HearthLayout.stockingRows == 8)
        #expect(HearthLayout.candles == 6)
    }

    // MARK: - Edges

    /// The right jamb, the slab and the shelf are on even pixels, counted from
    /// the top left the way the GPU does. The left jamb mirrors the right one,
    /// so on a canvas of odd width it can only be on a whole pixel.
    @Test func edgesLandOnEvenPixels() {
        for (width, height) in canvases {
            let shader = HearthLayout(width: width, height: height).shader
            let h = Float(height)
            let right = Float(width) / 2 + shader.halfWidth * h
            for pixel in [right, (1 - shader.floorY) * h, (1 - shader.shelfY) * h] {
                let off = abs(pixel - 2 * (pixel / 2).rounded())
                #expect(off < 0.01, "\(pixel) of \(width)×\(height)")
            }
        }
    }

    /// Moving the edges must not move the picture.
    @Test func edgesStayWithinAPixelOfTheDesign() {
        for (width, height) in canvases {
            let shader = HearthLayout(width: width, height: height).shader
            let h = Float(height)
            let aspect = Float(width) / h
            let half = min(max(aspect / 2 - 0.045, 0.12), 0.5)
            #expect(abs(shader.halfWidth - half) * h < 1.01, "\(width)×\(height)")
            #expect(abs(shader.floorY - 0.155) * h < 1.01, "\(width)×\(height)")
            #expect(abs(shader.shelfY - 0.863) * h < 1.01, "\(width)×\(height)")
        }
    }

    /// The wood's own textures are read by canvas pixel, so they have to reach
    /// from jamb to jamb and down to the slab without a texel missing.
    @Test func theWoodCoversTheBottomOfTheOpening() {
        for (width, height) in canvases {
            let layout = HearthLayout(width: width, height: height)
            let shader = layout.shader
            let h = Float(height)
            let left = Float(width) / 2 - shader.halfWidth * h
            #expect(abs(shader.woodOrigin.x - left) < 0.01, "\(width)×\(height)")
            #expect(abs(Float(layout.woodSize.width) - 2 * shader.halfWidth * h) < 0.01, "\(width)×\(height)")
            let bottom = shader.woodOrigin.y + Float(layout.woodSize.height)
            #expect(abs(bottom - (1 - shader.floorY) * h) < 0.01, "\(width)×\(height)")
        }
    }

    // MARK: - Counts and sizes

    /// The shaders drop a stocking or a bulb that falls outside the canvas, but
    /// one that the counts leave out is missing from the picture.
    @Test func thereAreEnoughDecorations() {
        for (width, height) in canvases {
            let layout = HearthLayout(width: width, height: height)
            let shader = layout.shader
            let side = Float(width) / Float(height) / 2
            // Half the stockings hang on either side, from the opening outward.
            let hung = Float(layout.stockings / 2) * shader.hookSpacing
            #expect(shader.halfWidth + hung > side, "\(width)×\(height)")
            // `holidaysBulbVertex` starts a step or two left of the canvas, and
            // hangs each bulb somewhere in the middle third of its step.
            let first = (-side / shader.bulbSpacing).rounded(.down) - 1
            let last = first + Float(layout.bulbs) - 1
            #expect((first + 0.68) * shader.bulbSpacing < -side, "\(width)×\(height)")
            #expect((last + 0.32) * shader.bulbSpacing > side, "\(width)×\(height)")
        }
    }

    /// Drawn over more than 4 × 5 pixels, a texel of the flames shows as a step
    /// in their outline, and more of them than pixels would be a waste.
    @Test func flamesTakeFewerTexelsThanPixelsButEnough() {
        for (width, height) in canvases {
            let layout = HearthLayout(width: width, height: height)
            let opening = (0.69 - layout.shader.floorY) * Float(height)
            #expect(layout.sheetSize.width <= layout.woodSize.width, "\(width)×\(height)")
            #expect(layout.sheetSize.height <= height, "\(width)×\(height)")
            #expect(Float(layout.sheetSize.width) * 4 >= Float(layout.woodSize.width), "\(width)×\(height)")
            #expect(Float(layout.sheetSize.height) * 5 >= opening, "\(width)×\(height)")
        }
    }

    /// A 3D texture can have at most 2048 texels to a side, and Metal aborts when
    /// it is asked for a bigger one.
    @Test func aHugeCanvasStaysWithinTheLimits() {
        for (width, height) in [(16384, 10240), (10240, 16384), (16384, 16384)] {
            let size = HearthLayout(width: width, height: height).sheetSize
            #expect(size.width <= 2048 && size.height <= 2048, "\(width)×\(height)")
        }
    }

    /// Metal aborts on a texture without texels, and a window can be a pixel
    /// wide while it is being laid out.
    @Test func aTinyCanvasStillHasTextures() {
        for (width, height) in [(1, 1), (0, 0), (1, 900), (900, 1), (2, 2)] {
            let layout = HearthLayout(width: width, height: height)
            #expect(layout.woodSize.width >= 1 && layout.woodSize.height >= 1, "\(width)×\(height)")
            #expect(layout.sheetSize.width >= 1 && layout.sheetSize.height >= 1, "\(width)×\(height)")
        }
    }
}
