import CoreText
import Foundation
import Metal
import simd

/// The letters on the machine that Bars draws, and the scale of its needles.
///
/// They are drawn once, with the fonts of the Mac, into textures that don't depend on the size of the window.
/// What is engraved where is up to `labels(on:)`.
nonisolated struct Engraving {
    /// Everything that is written on it.
    enum Word: String, CaseIterable {
        case brand = "SYNESTHIA"
        case kind = "SPECTRUM ANALYZER"
        case left = "LEFT"
        case right = "RIGHT"
        case level = "LEVEL"
        case display = "DISPLAY"
        case bars = "BARS"
        case mirror = "MIRROR"
        case scroll = "SCROLL"
        case low = "MIN"
        case high = "MAX"
        case hz31 = "31"
        case hz63 = "63"
        case hz125 = "125"
        case hz250 = "250"
        case hz500 = "500"
        case hz1k = "1k"
        case hz2k = "2k"
        case hz4k = "4k"
        case hz8k = "8k"
        case hz16k = "16k"
        case db0 = "0"
        case db10 = "10"
        case db20 = "20"
        case db30 = "30"
        case db40 = "40"
        case db50 = "50"
        case db60 = "60"
        case now = "NOW"
        case hz = "Hz"

        /// The name on the machine is set wider than what says what a part is for.
        fileprivate var font: (name: String, spacing: CGFloat) {
            switch self {
            case .brand: ("Futura-Medium", 0.42)
            case .kind, .left, .right, .level, .display: ("HelveticaNeue-Medium", 0.20)
            case .bars, .mirror, .scroll, .low, .high: ("HelveticaNeue-Medium", 0.12)
            default: ("HelveticaNeue-Medium", 0.03)
            }
        }

        static let hertz: [(Word, Double)] = [
            (.hz31, 31.5), (.hz63, 63), (.hz125, 125), (.hz250, 250), (.hz500, 500), (.hz1k, 1_000),
            (.hz2k, 2_000),
            (.hz4k, 4_000), (.hz8k, 8_000), (.hz16k, 15_300),
        ]
        static let decibels: [(Word, Float)] = [
            (.db0, 0), (.db10, 10), (.db20, 20), (.db30, 30), (.db40, 40), (.db50, 50), (.db60, 60),
        ]
    }

    /// One of them in the picture. Mirrored by `BarsLabel` in Bars.metal.
    struct Label: Equatable {
        /// The middle, and half of the width and the height.
        var place: SIMD4<Float>
        /// The corner in the texture that belongs to the left and the top, and the one across.
        var texels: SIMD4<Float>
        /// 1 behind the glass of the display and 0 on the metal, how strong it is, how high a capital letter
        /// is, and in which layout it is there (`Scale`).
        var look: SIMD4<Float>
    }

    /// Which layout of the display a label belongs to: any, or one of `MeterBridge.Layout`, in the same
    /// order.
    enum Scale: Float { case any, bars, mirrored, scrolling }

    /// Capital letters are so many texels high.
    private static let capital: CGFloat = 44
    /// And those of the hertz are so high in the picture.
    private static let small: Float = 0.0115
    private static let size = (width: 1024, height: 1024)
    /// The face of a needle instrument.
    private static let face = (width: 1088, height: 640)

    let letters: any MTLTexture
    let dial: any MTLTexture
    private let places: [Word: SIMD4<Float>]

    /// Off the main actor. It waits for the GPU, which makes the smaller sizes.
    init(device: any MTLDevice, queue: any MTLCommandQueue) throws {
        let gray = CGColorSpaceCreateDeviceGray(), color = CGColorSpaceCreateDeviceRGB()
        guard
            let page = CGContext(
                data: nil, width: Self.size.width, height: Self.size.height, bitsPerComponent: 8,
                bytesPerRow: Self.size.width, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue),
            let face = CGContext(
                data: nil, width: Self.face.width, height: Self.face.height, bitsPerComponent: 8,
                bytesPerRow: 4 * Self.face.width, space: color,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw VisualizerError.allocationFailed("The letters of Bars") }
        places = Self.write(on: page)
        Self.print(on: face)
        letters = try Self.texture(page, .r8Unorm, "Letters", device)
        dial = try Self.texture(face, .rgba8Unorm, "Dial", device)
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else {
            throw VisualizerError.allocationFailed("The letters of Bars")
        }
        encoder.generateMipmaps(for: letters)
        encoder.generateMipmaps(for: dial)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
    }

    private static func texture(
        _ context: CGContext, _ format: MTLPixelFormat, _ label: String, _ device: any MTLDevice
    ) throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: context.width, height: context.height, mipmapped: true)
        descriptor.usage = .shaderRead
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor), let bytes = context.data else {
            throw VisualizerError.allocationFailed(label)
        }
        texture.label = label
        texture.replace(
            region: MTLRegionMake2D(0, 0, context.width, context.height), mipmapLevel: 0, withBytes: bytes,
            bytesPerRow: context.bytesPerRow)
        return texture
    }

    // MARK: Drawing them

    private static func line(_ text: String, font: String, capital: CGFloat, spacing: CGFloat = 0) -> CTLine {
        let trial = CTFontCreateWithName(font as CFString, 100, nil)
        let size = 100 * capital / CTFontGetCapHeight(trial)
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName(font as CFString, size, nil),
            kCTKernAttributeName: spacing * size, kCTForegroundColorFromContextAttributeName: true,
        ]
        return CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    /// Writes them one after the other and says where each is.
    private static func write(on page: CGContext) -> [Word: SIMD4<Float>] {
        page.setFillColor(gray: 1, alpha: 1)
        var places: [Word: SIMD4<Float>] = [:]
        let (edge, step) = (CGFloat(12), 2 * capital)
        var (x, y) = (edge, CGFloat(size.height) - step + 0.5 * (step - capital))
        for word in Word.allCases {
            let line = line(word.rawValue, font: word.font.name, capital: capital, spacing: word.font.spacing)
            // The space after the last letter isn't part of it.
            let space = CGFloat(CTLineGetTrailingWhitespaceWidth(line))
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) - space
            if x + width + edge > CGFloat(size.width) {
                x = edge
                y -= step
            }
            page.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, page)
            // Half a letter more above and below, for whatever hangs over.
            let height = CGFloat(size.height)
            places[word] = SIMD4(
                Float(x - 6), Float(height - y - 1.4 * capital), Float(x + width + 6),
                Float(height - y + 0.4 * capital))
            x += width + 2 * edge + 12
        }
        return places
    }

    /// The marks of the scale, in VU, and the ones that have a number.
    static let marks: [(vu: Float, number: String?)] = [
        (-20, "20"), (-10, "10"), (-7, "7"), (-6, nil), (-5, "5"), (-4, nil), (-3, "3"), (-2, "2"), (-1, "1"),
        (0, "0"),
        (1, "1"), (2, "2"), (3, "3"),
    ]
    /// How far a needle turns from one end to the other, in radians, where it turns, and how long it is. Half
    /// the height of the face is 1, and its middle is 0. Mirrored by `kBarsTurn`, `kBarsPivot` and
    /// `kBarsNeedle`.
    static let turn: Float = 1.60
    static let pivot: Float = -1.22
    static let needle: Float = 1.80

    /// Black print in the red channel and red print in the green one.
    private static func print(on face: CGContext) {
        let (width, height) = (CGFloat(self.face.width), CGFloat(self.face.height))
        face.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        face.fill(CGRect(x: 0, y: 0, width: width, height: height))
        face.translateBy(x: width / 2, y: height / 2)
        face.scaleBy(x: height / 2, y: height / 2)
        let (black, red) = (
            CGColor(red: 1, green: 0, blue: 0, alpha: 1), CGColor(red: 0, green: 1, blue: 0, alpha: 1)
        )
        let middle = CGPoint(x: 0, y: CGFloat(pivot))
        func angle(_ deflection: Float) -> CGFloat { .pi / 2 - CGFloat(turn * (deflection - 0.5)) }
        func point(_ angle: CGFloat, _ radius: CGFloat) -> CGPoint {
            CGPoint(x: middle.x + radius * cos(angle), y: middle.y + radius * sin(angle))
        }
        func arc(_ from: Float, _ to: Float, _ radius: CGFloat, _ width: CGFloat, _ color: CGColor) {
            face.setStrokeColor(color)
            face.setLineWidth(width)
            face.addArc(
                center: middle, radius: radius, startAngle: angle(from), endAngle: angle(to), clockwise: true)
            face.strokePath()
        }
        func text(
            _ text: String, _ font: String, _ capital: CGFloat, at: CGPoint, turned: CGFloat, _ color: CGColor
        ) {
            // CoreText makes the outlines at the size that it is asked for, so this is asked in points.
            let line = line(text, font: font, capital: capital * 100)
            let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            face.saveGState()
            face.translateBy(x: at.x, y: at.y)
            face.rotate(by: turned)
            face.scaleBy(x: 0.01, y: 0.01)
            face.setFillColor(color)
            face.textPosition = CGPoint(x: -width / 2, y: -capital * 50)
            CTLineDraw(line, face)
            face.restoreGState()
        }
        let radius: CGFloat = 1.74
        let zero = MeterBridge.deflection(0)
        arc(MeterBridge.deflection(-20), zero, radius, 0.014, black)
        arc(zero, 1, radius + 0.022, 0.058, red)
        for mark in marks {
            let turned = angle(MeterBridge.deflection(mark.vu))
            let color = mark.vu > 0 ? red : black
            let isLong = mark.number != nil
            face.setStrokeColor(color)
            face.setLineWidth(isLong ? 0.020 : 0.012)
            face.move(to: point(turned, radius))
            face.addLine(to: point(turned, radius + (isLong ? 0.115 : 0.075)))
            face.strokePath()
            if let number = mark.number {
                text(
                    number, "HelveticaNeue-Medium", 0.105, at: point(turned, radius + 0.205),
                    turned: turned - .pi / 2, color)
            }
        }
        // Below it what share of the voltage that is, as on the real ones.
        arc(0, zero, radius - 0.075, 0.007, black)
        for share in stride(from: 0, through: 100, by: 10) {
            let turned = angle(Float(share) / 100 * zero)
            face.setStrokeColor(black)
            face.setLineWidth(0.007)
            face.move(to: point(turned, radius - 0.075))
            face.addLine(to: point(turned, radius - (share.isMultiple(of: 20) ? 0.125 : 0.105)))
            face.strokePath()
            if share.isMultiple(of: 20) {
                text(
                    "\(share)", "HelveticaNeue", 0.056, at: point(turned, radius - 0.180),
                    turned: turned - .pi / 2, black)
            }
        }
        text("VU", "HelveticaNeue-Medium", 0.20, at: CGPoint(x: 0, y: -0.20), turned: 0, black)
        text("\u{2212}", "HelveticaNeue-Medium", 0.12, at: CGPoint(x: -1.52, y: 0.62), turned: 0, black)
        text("+", "HelveticaNeue-Medium", 0.12, at: CGPoint(x: 1.52, y: 0.62), turned: 0, red)
    }

    // MARK: Where they go

    /// Which hertz are written below the display, from the right to the left, and where, for a sound with so
    /// many samples a second. What no band has isn't there, and neither is what would touch the one beside
    /// it: in the bass they are close together.
    func hertz(on field: Faceplate.Box, rate: Double) -> [(word: Word, x: Float)] {
        var (written, end) = ([(word: Word, x: Float)](), Float.infinity)
        for (word, hertz) in Word.hertz.reversed() {
            guard let texels = places[word], let share = MeterBridge.place(ofHertz: hertz, rate: rate)
            else { continue }
            let x = field.left + 2 * field.half.x * share
            let half = (texels.z - texels.x) * Self.small / Float(Self.capital) / 2
            guard x + half < end else { continue }
            written.append((word, x))
            end = x - half
        }
        return written
    }

    /// The labels of a machine. `pixels` is how high the picture is: letters that would be a blur are left
    /// out. `rate` is that of the sound.
    func labels(on plate: Faceplate, pixels: Float, rate: Double = 48_000) -> [Label] {
        var labels: [Label] = []
        enum Side { case left, middle, right }
        func put(
            _ word: Word, _ x: Float, _ y: Float, _ height: Float, _ side: Side = .middle,
            glass: Bool = false,
            strength: Float = 1, scale: Scale = .any
        ) {
            guard let texels = places[word], height * pixels > 4.2 else { return }
            let unit = height / Float(Self.capital)
            let half = SIMD2(texels.z - texels.x, texels.w - texels.y) * unit / 2
            let middle = side == .middle ? x : side == .left ? x + half.x : x - half.x
            let size = SIMD4(
                Float(Self.size.width), Float(Self.size.height), Float(Self.size.width),
                Float(Self.size.height))
            labels.append(
                Label(
                    place: SIMD4(middle, y, half.x, half.y), texels: texels / size,
                    look: SIMD4(glass ? 1 : 0, strength, height, scale.rawValue)))
        }
        let (field, glass) = (plate.field, plate.display)
        for (word, x) in hertz(on: field, rate: rate) {
            put(word, x, (field.bottom + glass.bottom) / 2 - 0.001, Self.small, glass: true)
        }
        put(
            .hz, (field.left + glass.left) / 2 + 0.004, (field.bottom + glass.bottom) / 2 - 0.001, 0.0095,
            glass: true, strength: 0.7)
        let isTight = field.half.y < 0.10
        for (word, below) in Word.decibels where !isTight || Int(below).isMultiple(of: 20) {
            put(
                word, field.left - 0.013, field.top - 2 * field.half.y * below / MeterBridge.decibels, 0.0105,
                .right,
                glass: true, scale: .bars)
        }
        for (word, below) in Word.decibels where Int(below).isMultiple(of: 20) && below < 50 {
            let up = field.half.y * (1 - below / MeterBridge.decibels)
            for y in [field.middle.y + up, field.middle.y - up] {
                put(word, field.left - 0.013, y, 0.0105, .right, glass: true, scale: .mirrored)
            }
        }
        // Where the display scrolls, a row is a moment and not a loudness.
        put(.now, field.left - 0.011, field.bottom + 0.006, 0.0085, .right, glass: true, scale: .scrolling)
        // The needles are the two channels. Beside the display there is room for that below them, and else
        // above.
        for (word, meter) in zip([Word.left, .right], plate.meters) {
            let y = plate.form == .wide ? meter.bottom - 0.026 : meter.top + 0.0165
            put(word, meter.middle.x, y, 0.0085)
        }
        let foot = plate.plate.bottom + 0.0215
        put(.brand, plate.display.left + 0.004, foot, 0.0135, .left)
        put(.kind, plate.display.right - 0.004, foot, 0.0085, .right, strength: 0.75)
        if plate.form != .narrow {
            for knob in plate.knobs.enumerated() {
                let isLevel = knob.offset == 0
                let (disc, reach) = (knob.element, knob.element.radius * 1.38)
                put(isLevel ? .level : .display, disc.middle.x, disc.middle.y - disc.radius - 0.026, 0.0085)
                for (word, turn) in isLevel
                    ? [(Word.low, -2.45), (.high, 2.45)] : [(.bars, -0.62), (.mirror, 0), (.scroll, 0.62)]
                {
                    let (turn, wide) = (Float(turn), Float(isLevel ? 1.0 : 1.12))
                    let out = isLevel ? reach : reach * (1 + 0.10 * abs(sin(turn)))
                    if isLevel || turn == 0 {
                        put(
                            word, disc.middle.x + out * wide * sin(turn),
                            disc.middle.y + out * cos(turn) - (isLevel ? 0 : 0.006), 0.0062, strength: 0.7)
                    } else {
                        put(
                            word, disc.middle.x + out * sin(turn), disc.middle.y + out * cos(turn) - 0.003,
                            0.0062,
                            turn < 0 ? .right : .left, strength: 0.7)
                    }
                }
            }
        }
        return labels
    }
}
