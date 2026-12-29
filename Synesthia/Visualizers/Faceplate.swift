import Foundation
import simd

/// Where everything is on the front of the machine that Bars draws.
///
/// The unit is the height of the picture where the front is, x goes to the right and y up, and 0 is the
/// middle of the front. A window of another shape gets another machine and not a stretched one: a square has
/// no room for the knobs and the scope, and a very wide one puts the needles beside the display.
nonisolated struct Faceplate {
    struct Box: Equatable {
        var middle: SIMD2<Float>
        var half: SIMD2<Float>

        init(_ x: Float, _ y: Float, _ halfWidth: Float, _ halfHeight: Float) {
            middle = SIMD2(x, y)
            half = SIMD2(halfWidth, halfHeight)
        }

        var left: Float { middle.x - half.x }
        var right: Float { middle.x + half.x }
        var bottom: Float { middle.y - half.y }
        var top: Float { middle.y + half.y }
        var floats: SIMD4<Float> { SIMD4(middle.x, middle.y, half.x, half.y) }
    }

    /// A round thing.
    struct Disc: Equatable {
        var middle: SIMD2<Float>
        var radius: Float

        init(_ x: Float, _ y: Float, _ radius: Float) {
            middle = SIMD2(x, y)
            self.radius = radius
        }

        var box: Box { Box(middle.x, middle.y, radius, radius) }
    }

    enum Form: Equatable { case narrow, usual, wide }

    /// As wide as high the face of a needle instrument is. The scale is printed for this.
    static let dial: Float = 1.7
    /// The display's glass around the segments: room for the decibels on the left and the hertz below.
    static let margin = (left: Float(0.052), right: Float(0.024), bottom: Float(0.036), top: Float(0.020))
    /// How high the machine stands above the desk.
    static let feet: Float = 0.022

    let form: Form
    let plate: Box
    /// The slab of glass, and within it where the segments are.
    let display: Box
    let field: Box
    /// The left one and the right one.
    let meters: [Box]
    let scope: Disc?
    /// How loud it is, and which way the display shows it.
    let knobs: [Disc]
    /// The four lamps of the bar, of which a waltz lights three: the middle of them, how far apart they are,
    /// and their radius.
    let lamps: (middle: SIMD2<Float>, pitch: Float, radius: Float)
    /// The small lamps that fill up in a Build: from the outer ends of this row to the lamps of the bar.
    let row: Box

    /// For a picture that is so many times as wide as it is high. Without the desk the machine takes its
    /// place.
    init(aspect: Float, hasDesk: Bool) {
        // Narrower than this everything gets smaller instead: `MeterBridge` goes farther away.
        let aspect = min(max(aspect, Self.narrowest), 6)
        form = aspect < 1.42 ? .narrow : aspect < 3.2 ? .usual : .wide
        switch form {
        case .narrow:
            let height: Float = hasDesk ? 0.74 : 0.94
            let width = 0.925 * aspect
            let (right, top) = (width / 2, height / 2)
            plate = Box(0, 0, right, top)
            let meterHalf = min((width - 3 * 0.036) / 4, hasDesk ? 0.215 : 0.25)
            let meterHeight = meterHalf / Self.dial
            let meterY = top - 0.036 - meterHeight
            meters = [
                Box(-right / 2 + 0.009, meterY, meterHalf, meterHeight),
                Box(right / 2 - 0.009, meterY, meterHalf, meterHeight),
            ]
            (scope, knobs) = (nil, [])
            let strip = meterY - meterHeight - 0.036
            lamps = (SIMD2(0, strip), 0.050, 0.0125)
            row = Box(0, strip, right - 0.05, 0.006)
            let (glassTop, glassBottom) = (strip - 0.034, -top + 0.044)
            display = Box(0, (glassTop + glassBottom) / 2, right - 0.03, (glassTop - glassBottom) / 2)
        case .usual:
            let height: Float = hasDesk ? 0.70 : 0.90
            let width = min(0.935 * aspect, 2.35)
            let (right, top) = (width / 2, height / 2)
            plate = Box(0, 0, right, top)
            let bandHalf: Float = hasDesk ? 0.106 : 0.122
            let knob = 0.66 * bandHalf
            let round = 0.93 * bandHalf
            let meterHalf = min(Self.dial * bandHalf, (width - 4 * knob - 2 * round - 6 * 0.040) / 4)
            let meterHeight = meterHalf / Self.dial
            let gap = (width - 4 * knob - 2 * round - 4 * meterHalf) / 6
            let bandY = top - 0.034 - bandHalf
            let knobX = right - gap - knob
            let meterX = knobX - knob - gap - meterHalf
            meters = [
                Box(-meterX, bandY, meterHalf, meterHeight), Box(meterX, bandY, meterHalf, meterHeight),
            ]
            scope = Disc(0, bandY, round)
            knobs = [Disc(-knobX, bandY + 0.008, knob), Disc(knobX, bandY + 0.008, knob)]
            let strip = bandY - bandHalf - 0.037
            lamps = (SIMD2(0, strip), 0.052, 0.0125)
            row = Box(0, strip, right - 0.055, 0.006)
            let (glassTop, glassBottom) = (strip - 0.034, -top + 0.044)
            display = Box(0, (glassTop + glassBottom) / 2, right - 0.034, (glassTop - glassBottom) / 2)
        case .wide:
            let height: Float = hasDesk ? 0.68 : 0.88
            let width = min(0.95 * aspect, 4.0)
            let (right, top) = (width / 2, height / 2)
            plate = Box(0, 0, right, top)
            let meterHalf: Float = hasDesk ? 0.27 : 0.29
            let meterHeight = meterHalf / Self.dial
            let round: Float = hasDesk ? 0.145 : 0.18
            let knob: Float = hasDesk ? 0.082 : 0.10
            let gap: Float = 0.055
            // From left to right: the scope, a needle, the display, a needle, two knobs.
            let (left, end) = (-right + gap, right - gap)
            scope = Disc(left + round, 0.02, round)
            let reach = 0.5 * height - 0.10 - knob
            knobs = [Disc(end - knob, reach, knob), Disc(end - knob, -reach + 0.03, knob)]
            let inner = (left: left + 2 * round + gap, right: end - 2 * knob - gap)
            meters = [
                Box(inner.left + meterHalf, 0.02, meterHalf, meterHeight),
                Box(inner.right - meterHalf, 0.02, meterHalf, meterHeight),
            ]
            let glass = (left: inner.left + 2 * meterHalf + gap, right: inner.right - 2 * meterHalf - gap)
            let middle = (glass.left + glass.right) / 2
            let strip = top - 0.052
            lamps = (SIMD2(middle, strip), 0.056, 0.0135)
            let half = (glass.right - glass.left) / 2
            row = Box(middle, strip, half - 0.02, 0.006)
            let (glassTop, glassBottom) = (strip - 0.038, -top + 0.044)
            display = Box(middle, (glassTop + glassBottom) / 2, half, (glassTop - glassBottom) / 2)
        }
        let margin = Self.margin
        field = Box(
            display.middle.x + (margin.left - margin.right) / 2,
            display.middle.y + (margin.bottom - margin.top) / 2,
            display.half.x - (margin.left + margin.right) / 2,
            display.half.y - (margin.bottom + margin.top) / 2)
    }

    /// Below this a picture shows the machine of this shape, as small as it has to be.
    static let narrowest: Float = 0.95

    /// Everything that lies on the plate and takes up room there.
    var parts: [Box] {
        [display] + meters + [scope?.box].compactMap(\.self) + knobs.map(\.box) + [
            Box(lamps.middle.x, lamps.middle.y, 1.5 * lamps.pitch + lamps.radius, lamps.radius)
        ]
    }

    /// How far a lamp of the row is from its middle, `index` of `count` on either side, from the outer end to
    /// the lamps of the bar.
    func rowLamp(_ index: Int, of count: Int) -> Float {
        let inner = 1.5 * lamps.pitch + 0.045
        return row.half.x - (row.half.x - inner) * Float(index) / Float(max(count - 1, 1))
    }
}
