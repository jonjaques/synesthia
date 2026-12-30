import CoreVideo
import Foundation
import IOSurface
import MediaAccessibility

/// Counts flashes after WCAG, success criterion 2.3.1: more than three a second must not cover more than a quarter
/// of any 10° of the view.
///
/// The picture is averaged over a grid of cells. A cell turns when its luminance rises or falls by a tenth
/// of the brightest possible, with the darker side below 0.80. A flash is a turn and its opposite, so a cell
/// flashes too often when it turns seven times within a second.
///
/// Red has two definitions, and it counts if either of them says so. Both are about a change to or from a red with
/// R / (R + G + B) of at least 0.8. In WCAG 2.2 the color has to move by 0.2 in the CIE 1976 diagram, whatever the
/// brightness. In WCAG 2.0 and 2.1 it is R - G - B that has to change, by a sixteenth of what it can be. Only
/// the first sees black turn into a very dark red, and only the second a dark red into a bright one: both have
/// the same place in the diagram.
///
/// WCAG speaks of flashes that occur concurrently. Taken literally with cells of 0.3°, that would forbid
/// everything that moves, because a line that passes a cell makes it turn twice. So there are two counts.
/// `inStep` takes the small cells, and only those that turn at the same moment. `inPatches` takes any that
/// flash too often, but averages over 1.25°, where fine lines don't show.
nonisolated struct FlashMeter {
    typealias Turn = (frame: Int, up: Bool)
    /// Of every cell. Red has them once for each definition.
    typealias Turns = (light: [[Turn]], red: [[[Turn]]])

    private static let columns = 160
    private static let rows = 100
    /// A side of 10°, in cells: a fifth of the width, as on a 27-inch display at arm's length.
    private static let window = columns / 5
    /// A side of a patch, in cells.
    private static let patch = 4

    /// The average color of every cell, in linear light. The frames come 60 times a second.
    private var frames: [[SIMD3<Float>]] = []

    private static let linear: [Float] = (0..<256).map {
        let x = Float($0) / 255
        return x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4)
    }

    /// Where a color is in the CIE 1976 diagram, on a screen that reflects a little of the room. Black has no
    /// color, and that makes it white. It used to be white below a certain brightness and itself above. Then a
    /// steady dark red flashed whenever it got a trace brighter or darker right there, and the `embers` are here
    /// to notice. With this much of the room, a red strobe from black still counts from the same red on.
    private static func chromaticity(_ color: SIMD3<Float>) -> SIMD2<Float> {
        let c = color + 0.0013
        let x = (c * SIMD3(0.4124, 0.3576, 0.1805)).sum()
        let y = (c * SIMD3(0.2126, 0.7152, 0.0722)).sum()
        let z = (c * SIMD3(0.0193, 0.1192, 0.9505)).sum()
        return SIMD2(4 * x, 9 * y) / (x + 15 * y + 3 * z)
    }

    /// Takes in one frame of BGRA bytes.
    mutating func add(_ bytes: [UInt8], width: Int, height: Int) {
        var sum = [SIMD3<Float>](repeating: .zero, count: Self.columns * Self.rows)
        var count = [Float](repeating: 0, count: sum.count)
        for y in stride(from: 0, to: height, by: 2) {
            for x in stride(from: 0, to: width, by: 2) {
                let i = (y * width + x) * 4
                let cell = (y * Self.rows / height) * Self.columns + x * Self.columns / width
                let (r, g, b) = (Int(bytes[i + 2]), Int(bytes[i + 1]), Int(bytes[i]))
                sum[cell] += SIMD3(Self.linear[r], Self.linear[g], Self.linear[b])
                count[cell] += 1
            }
        }
        frames.append(zip(sum, count).map { $0 / max($1, 1) })
    }

    /// The largest share of any 10° whose cells flash too often and turn at the same moments. It doesn't
    /// matter which way, because stripes that change places flash too.
    func inStep() -> (light: Float, red: Float) {
        let turns = Self.turns(in: frames)
        func largest(_ turns: [[Turn]]) -> Float {
            max(together(turns, isFast: false), together(turns, isFast: true))
        }
        return (largest(turns.light), turns.red.map(largest).max()!)
    }

    /// The second in which it flashes most: how often every patch turned, and what was to be seen.
    struct Worst {
        let columns = FlashMeter.columns / FlashMeter.patch
        /// Seconds after the first frame.
        let start: Double
        let turns: [Int]
        /// Every cell of a frame from the middle of it, in linear light.
        let frame: [SIMD3<Float>]
        let frameColumns = FlashMeter.columns
    }

    /// The largest share of any 10° whose patches flash too often within the same second, in step or not.
    func inPatches() -> (light: Float, red: Float, worst: Worst) {
        let (side, columns) = (Self.patch, Self.columns / Self.patch)
        let turns = Self.turns(
            in: frames.map { frame in
                (0..<columns * Self.rows / side).map { patch in
                    let corner = patch / columns * side * Self.columns + patch % columns * side
                    return (0..<side * side).reduce(SIMD3.zero) {
                        $0 + frame[corner + $1 / side * Self.columns + $1 % side]
                    } / Float(side * side)
                }
            })
        let light = often([turns.light], columns: columns, side: Self.window / side)
        let red = often(turns.red, columns: columns, side: Self.window / side)
        let worst = red.share > light.share ? red : light
        return (
            light.share, red.share,
            Worst(
                start: Double(worst.start) / 60, turns: worst.turns,
                frame: frames[min(worst.start + 30, frames.count - 1)])
        )
    }

    /// The largest share of any 10° whose patches turn more than six times within the same second, the first
    /// frame of that second, and how often every patch turned in it. Where none turns too often, it is the
    /// second with the most turns. `turns` has those of every patch for each definition, and the one that sees more
    /// of them counts.
    private func often(
        _ turns: [[[Turn]]], columns: Int, side: Int
    ) -> (share: Float, start: Int, turns: [Int]) {
        let seconds = stride(from: 0, through: max(0, frames.count - 60), by: 6).map { start in
            let counts = turns[0].indices.map { patch in
                turns.map { $0[patch].count { $0.frame >= start && $0.frame < start + 60 } }.max()!
            }
            let tooMany: [Float] = counts.map { $0 > 6 ? 1 : 0 }
            let share =
                tooMany.contains(1) ? Windows(tooMany, columns: columns, side: side).largest() : 0
            return (share: share, start: start, turns: counts)
        }
        return seconds.max { ($0.share, $0.turns.reduce(0, +)) < ($1.share, $1.turns.reduce(0, +)) }!
    }

    /// When every cell turned, in brightness and in red.
    private static func turns(in frames: [[SIMD3<Float>]]) -> Turns {
        let cells = 0..<(frames.first?.count ?? 0)
        let light = cells.map { cell in
            let light = frames.map { ($0[cell] * SIMD3(0.2126, 0.7152, 0.0722)).sum() }
            return turns(of: light, by: 0.1) { min(light[$0], light[$1]) < 0.8 }
        }
        func isRed(_ color: SIMD3<Float>, from least: Float) -> Bool {
            color.x > least && color.x / color.sum() >= 0.8
        }
        let moved = cells.map { cell in
            let isRed = frames.map { isRed($0[cell], from: 0.02) }
            guard isRed.contains(true) else { return [Turn]() }
            let color = frames.map { chromaticity($0[cell]) }
            // A distance in the diagram is the longest of its shadows. Eight directions find it to 2%.
            return (0..<8).map { direction in
                let angle = Float(direction) * .pi / 8
                let along = SIMD2(cos(angle), sin(angle))
                return turns(of: color.map { ($0 * along).sum() }, by: 0.2) { isRed[$0] || isRed[$1] }
            }.max { $0.count < $1.count }!
        }
        let grown = cells.map { cell in
            let isRed = frames.map { isRed($0[cell], from: 0) }
            guard isRed.contains(true) else { return [Turn]() }
            // 20 of 320, as WCAG has it.
            let red = frames.map { max($0[cell].x - $0[cell].y - $0[cell].z, 0) }
            return turns(of: red, by: 0.0625) { isRed[$0] || isRed[$1] }
        }
        return (light, [moved, grown])
    }

    /// When something turned around by at least `step`, if the frame it turned at and the one where it got
    /// so far may count.
    private static func turns(
        of values: [Float], by step: Float, counts: (Int, Int) -> Bool
    ) -> [Turn] {
        var turns: [Turn] = []
        var (low, high) = (0, 0)
        for (frame, now) in values.enumerated().dropFirst() {
            // Until the first turn it isn't known which way it is going, so both ends are kept. With only one
            // of them, a strobe that is first seen halfway up would never count.
            if turns.last?.up != false, now > values[high] { high = frame }
            if turns.last?.up != true, now < values[low] { low = frame }
            if turns.last?.up != true, now - values[low] >= step, counts(low, frame) {
                turns.append((frame, true))
                high = frame
            } else if turns.last?.up != false, values[high] - now >= step, counts(high, frame) {
                turns.append((frame, false))
                low = frame
            }
        }
        return turns
    }

    /// The largest share of any 10° whose cells turn at the same moments, more than six of them in a second.
    ///
    /// Up to about 7 Hz a moment lasts three frames, because not all cells turn in the very same one. Between
    /// two moments it has to come to rest, or it is only a picture where something always moves. Beyond that
    /// the turns come too close together for it, and only cells that turn in the same frame count.
    private func together(_ turns: [[Turn]], isFast: Bool) -> Float {
        let (limit, reach) = isFast ? (14, 0) : (6, 1)
        // 1 where a cell turns now, if it does so too often.
        var turning = [[Float]](repeating: [Float](repeating: 0, count: turns.count), count: frames.count)
        for (cell, turns) in turns.enumerated() where turns.count > limit {
            for first in 0..<turns.count - limit where turns[first + limit].frame - turns[first].frame < 60 {
                for turn in turns[first...first + limit] {
                    for frame in max(0, turn.frame - reach)...min(frames.count - 1, turn.frame + reach) {
                        turning[frame][cell] = 1
                    }
                }
            }
        }
        let windows = turning.map { Windows($0, columns: Self.columns, side: Self.window) }
        var worst: Float = 0
        for y in stride(from: 0, through: Self.rows - Self.window, by: 4) {
            for x in stride(from: 0, through: Self.columns - Self.window, by: 4) {
                let shares = windows.map { $0.share(x, y) }
                // The largest share that turns seven times within a second.
                var share: Float = 1
                while share > worst {
                    var turned: [Int] = []
                    var rested = true
                    for (frame, now) in shares.enumerated() {
                        if rested || isFast, now >= share {
                            turned.append(frame)
                            rested = false
                        } else if now < share / 2 {
                            rested = true
                        }
                    }
                    if zip(turned, turned.dropFirst(6)).contains(where: { $1 - $0 < 60 }) {
                        worst = share
                    }
                    share -= 0.02
                }
            }
        }
        return worst
    }

    /// Averages over square windows, from running sums.
    private struct Windows {
        let columns: Int
        let rows: Int
        let side: Int
        private var sums: [Float]

        init(_ cells: [Float], columns: Int, side: Int) {
            self.columns = columns
            self.rows = cells.count / columns
            self.side = side
            sums = [Float](repeating: 0, count: (columns + 1) * (rows + 1))
            for y in 0..<rows {
                var row: Float = 0
                for x in 0..<columns {
                    row += cells[y * columns + x]
                    sums[(y + 1) * (columns + 1) + x + 1] = sums[y * (columns + 1) + x + 1] + row
                }
            }
        }

        func share(_ x: Int, _ y: Int) -> Float {
            func sum(_ x: Int, _ y: Int) -> Float { sums[y * (columns + 1) + x] }
            let inside = sum(x + side, y + side) - sum(x, y + side) - sum(x + side, y) + sum(x, y)
            return inside / Float(side * side)
        }

        func largest() -> Float {
            var largest: Float = 0
            for y in 0...(rows - side) {
                for x in 0...(columns - side) { largest = max(largest, share(x, y)) }
            }
            return largest
        }
    }
}

/// The detector behind "Dim flashing lights" in macOS. It sees what the counts above can't, and it misses
/// strobes between two grays or two reds, so a picture has to pass all of them.
///
/// While nothing else uses the GPU it says the same about the same frames every time, to the last digit. If anything
/// does, it says too little or too much: anything from 0 to 32 of 100 about frames that are a 0, and 0 to 18 about an
/// 18. How busy the CPU is doesn't matter. So there are two that take turns, and if they don't agree, something has
/// disturbed them. More of them, or two at the same moment, disturb each other.
nonisolated final class MacDetector {
    /// The strongest flashing that either has seen so far, from 0 to 100.
    var strongest: Float { max(seen.0, seen.1) }
    /// The same, or nil if they don't agree. That they do is no proof: both can be wrong alike, above all with a 0.
    var answer: Float? { abs(seen.0 - seen.1) < 0.1 ? strongest : nil }
    private var seen: (Float, Float) = (0, 0)
    private let processors = (MAFlashingLightsProcessor(), MAFlashingLightsProcessor())
    private let input: IOSurface
    private var output: IOSurfaceRef
    private let bytesPerRow: Int
    private var frame = 0.0

    init(width: Int, height: Int) {
        let properties: [IOSurfacePropertyKey: any Sendable] = [
            .width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA,
        ]
        input = IOSurface(properties: properties)!
        output = unsafeBitCast(IOSurface(properties: properties)!, to: IOSurfaceRef.self)
        bytesPerRow = width * 4
    }

    /// Takes in one frame of BGRA bytes. The frames come 60 times a second.
    func add(_ bytes: [UInt8]) {
        input.lock(options: [], seed: nil)
        bytes.withUnsafeBytes { bytes in
            for row in 0..<input.height {
                memcpy(
                    input.baseAddress + row * input.bytesPerRow, bytes.baseAddress! + row * bytesPerRow,
                    bytesPerRow)
            }
        }
        input.unlock(options: [], seed: nil)
        frame += 1
        look(processors.0, &seen.0)
        look(processors.1, &seen.1)
    }

    private func look(_ processor: MAFlashingLightsProcessor, _ strongest: inout Float) {
        // What macOS can't judge hasn't passed.
        guard processor.canProcessSurface(input) else {
            strongest = 100
            return
        }
        let seen = processor.processSurface(
            input, outSurface: &output, timestamp: 1000 + frame / 60, options: nil)
        strongest = seen.surfaceProcessed ? max(strongest, seen.intensityLevel) : 100
    }
}
