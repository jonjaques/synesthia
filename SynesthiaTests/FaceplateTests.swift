import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for where everything is on the front of Bars' machine, in windows of any shape.
@MainActor
struct FaceplateTests {

    private static let aspects: [Float] = [0.5, 0.95, 1, 1.2, 1.41, 1.43, 1.6, 1.78, 2.33, 3.1, 3.3, 3.56, 5]
    private static let plates = aspects.flatMap { aspect in
        [true, false].map { Faceplate(aspect: aspect, hasDesk: $0) }
    }

    private static func apart(_ a: Faceplate.Box, _ b: Faceplate.Box) -> Float {
        max(
            abs(a.middle.x - b.middle.x) - a.half.x - b.half.x,
            abs(a.middle.y - b.middle.y) - a.half.y - b.half.y)
    }

    @Test func nothingOverlapsAndNothingIsOutside() {
        for plate in Self.plates {
            for (index, part) in plate.parts.enumerated() {
                #expect(part.half.x > 0.01 && part.half.y > 0.01, "\(plate.form)")
                #expect(
                    part.left > plate.plate.left + 0.015 && part.right < plate.plate.right - 0.015,
                    "\(plate.form)")
                #expect(
                    part.bottom > plate.plate.bottom + 0.015 && part.top < plate.plate.top - 0.015,
                    "\(plate.form)")
                for other in plate.parts[(index + 1)...] {
                    #expect(Self.apart(part, other) > 0.008, "\(plate.form)")
                }
            }
            // The row of small lamps goes between them, and ends before the lamps of the bar.
            for part in plate.meters + [plate.display] { #expect(Self.apart(plate.row, part) > 0.004) }
            #expect(plate.field.left > plate.display.left && plate.field.right < plate.display.right)
            #expect(plate.field.bottom > plate.display.bottom && plate.field.top < plate.display.top)
        }
    }

    /// The scale is printed for one shape, and the display is what it is all about.
    @Test func theNeedlesKeepTheirShapeAndTheDisplayIsTheLargest() {
        for plate in Self.plates {
            #expect(plate.meters.count == 2)
            for meter in plate.meters { #expect(abs(meter.half.x / meter.half.y - Faceplate.dial) < 0.001) }
            let area = { (box: Faceplate.Box) in box.half.x * box.half.y }
            #expect(area(plate.display) > 1.3 * area(plate.meters[0]), "\(plate.form), \(plate.plate)")
        }
    }

    /// A square leaves parts out. A very wide window gets a machine with everything beside one another, and
    /// its display isn't a strip.
    @Test func anotherShapeOfWindowGetsAnotherMachine() {
        let square = Faceplate(aspect: 1, hasDesk: true)
        #expect(square.form == .narrow && square.scope == nil && square.knobs.isEmpty)
        let usual = Faceplate(aspect: 1.6, hasDesk: true)
        #expect(usual.form == .usual && usual.scope != nil && usual.knobs.count == 2)
        let wide = Faceplate(aspect: 3.56, hasDesk: true)
        #expect(wide.form == .wide && wide.scope != nil && wide.knobs.count == 2)
        #expect(wide.plate.half.x > 3 * square.plate.half.x)
        #expect(wide.display.half.x / wide.display.half.y < 4)
        #expect(wide.meters[0].right < wide.display.left && wide.meters[1].left > wide.display.right)
    }

    @Test func withoutTheDeskTheMachineTakesItsPlace() {
        for aspect in Self.aspects {
            let (with, without) = (
                Faceplate(aspect: aspect, hasDesk: true), Faceplate(aspect: aspect, hasDesk: false)
            )
            #expect(without.plate.half.y > with.plate.half.y + 0.05)
            #expect(without.field.half.y > with.field.half.y + 0.02)
        }
    }

    /// What is engraved is beside what it is written for and never under it, also where two words are close.
    @Test func noLetterIsCovered() throws {
        let device = try #require(MetalRenderContext.shared?.device)
        let engraving = try Engraving(device: device, queue: #require(device.makeCommandQueue()))
        for plate in Self.plates {
            let labels = engraving.labels(on: plate, pixels: 1800)
            let boxes = labels.map { label in
                // Without the half a letter that is empty around them.
                (label, Faceplate.Box(label.place.x, label.place.y, label.place.z * 0.98, 0.5 * label.look.z))
            }
            #expect(labels.count > 15)
            for (index, (label, box)) in boxes.enumerated() {
                let isPrinted = label.look.x > 0.5
                if isPrinted {
                    #expect(box.left > plate.display.left && box.right < plate.display.right)
                    #expect(Self.apart(box, plate.field) > 0, "\(plate.form)")
                } else {
                    #expect(box.left > plate.plate.left && box.right < plate.plate.right, "\(plate.form)")
                    for part in plate.parts { #expect(Self.apart(box, part) > 0, "\(plate.form) \(box)") }
                }
                for (other, another) in boxes[(index + 1)...]
                where (other.look.x > 0.5) == isPrinted && [0, label.look.w].contains(other.look.w) {
                    #expect(Self.apart(box, another) > 0, "\(plate.form) \(box) \(another)")
                }
            }
            // In a small window there are none that nobody could read.
            let few = engraving.labels(on: plate, pixels: 300)
            #expect(few.count < labels.count && few.allSatisfy { $0.look.z * 300 > 4 })
        }
    }

    /// What the Analyzer makes of a tone.
    private func bands(of hertz: Double, loud: Float, rate: Double = 48_000) -> [Float] {
        let analyzer = AudioAnalyzer()
        analyzer.setAutoGainEnabled(false)
        for block in 0..<16 {
            let samples = (0..<2048).map {
                loud * Float(sin(2 * .pi * hertz * Double($0 + block * 2048) / rate))
            }
            analyzer.append(samples, count: 2048, sampleRate: rate, at: Double(block) * 2048 / rate)
        }
        let snapshot = analyzer.latest(at: 16 * 2048 / rate)
        #expect(snapshot.sampleRate == rate)
        return snapshot.bands
    }

    /// Below the display it says 125 where the column stands that a tone of 125 Hz fills, whatever the output
    /// of the Mac or a microphone does. In the bass every band is one value of the Analyzer's FFT, so the
    /// octaves aren't equally wide there. The letters used to say that they were, and what stood over 125 was
    /// 390 Hz.
    @Test(arguments: [16_000.0, 44_100, 48_000, 96_000, 192_000])
    func theHertzAreBelowTheColumnsThatHaveThem(rate: Double) throws {
        let device = try #require(MetalRenderContext.shared?.device)
        let engraving = try Engraving(device: device, queue: #require(device.makeCommandQueue()))
        for plate in Self.plates {
            let written = engraving.hertz(on: plate.field, rate: rate)
            #expect(written.count >= (rate < 20_000 ? 5 : 6), "\(written.map(\.word)) at \(rate)")
            #expect(plate.form == .narrow || rate != 48_000 || written.count == 9)
        }
        let field = Faceplate(aspect: 1.6, hasDesk: true).field
        for (word, x) in engraving.hertz(on: field, rate: rate) {
            let hertz = try #require(Engraving.Word.hertz.first { $0.0 == word }).1
            let bands = bands(of: hertz, loud: 0.2, rate: rate)
            let loudest = bands.indices.max { bands[$0] < bands[$1] }!
            let place = (x - field.left) / (2 * field.half.x) * 64
            #expect(
                (Float(loudest) - 0.3...Float(loudest) + 1.3).contains(place),
                "\(word.rawValue) is at \(place) of the bands and heard in \(loudest), at \(rate)")
        }
    }

    /// What the Analyzer makes of a tone, and of one that is 20 decibels quieter, is two numbers apart on the
    /// scale beside the columns. The scale of a mirrored display is that of half its height, up and down.
    @Test func theDecibelsAreThoseOfTheAnalyzer() throws {
        let heights = [Float(0.2), 0.02].map { bands(of: 1_000, loud: $0).max()! }
        let device = try #require(MetalRenderContext.shared?.device)
        let engraving = try Engraving(device: device, queue: #require(device.makeCommandQueue()))
        let plate = Faceplate(aspect: 1.6, hasDesk: true)
        func places(_ scale: Engraving.Scale) -> [Float] {
            engraving.labels(on: plate, pixels: 1800).filter { $0.look.w == scale.rawValue }.map(\.place.y)
                .sorted(by: >)
        }
        let (bars, mirrored) = (places(.bars), places(.mirrored))
        try #require(bars.count == 7 && mirrored.count == 6)
        let apart = 2 * plate.field.half.y * (heights[0] - heights[1])
        #expect(abs(bars[0] - plate.field.top) < 0.0001)
        #expect(zip(bars, bars.dropFirst(2)).allSatisfy { abs($0 - $1 - apart) < 0.002 }, "\(apart)")
        #expect(mirrored[0] == plate.field.top && mirrored[5] == plate.field.bottom)
        #expect(abs(mirrored[0] - mirrored[1] - apart / 2) < 0.001)
        #expect(places(.scrolling).count == 1, "a row is a moment and has no loudness")
    }

    /// Whatever gives off light on the front is in the picture of it that everything else gets its light
    /// from.
    @Test func everyLightIsInTheList() throws {
        let device = try #require(MetalRenderContext.shared?.device)
        let engraving = try Engraving(device: device, queue: #require(device.makeCommandQueue()))
        for plate in Self.plates {
            let machine = BarsVisualizer.Machine(plate, engraving, pixels: 1200)
            for solid in machine.meters + machine.scopes + machine.lamps + machine.row {
                #expect(machine.lights.contains(solid))
            }
            // By these numbers the shader finds out how bright each of them is.
            #expect(machine.lights.first?.box == plate.field.floats && machine.lights.first?.shape.y == 0)
            #expect(machine.meters.map(\.shape.y) == [1, 2] && machine.scopes.allSatisfy { $0.shape.y == 3 })
            #expect(machine.lamps.map(\.shape.y) == [4, 5, 6, 7])
            #expect(machine.lamps.map(\.box.x) == machine.lamps.map(\.box.x).sorted())
            let row = (0..<MeterBridge.rowLamps).map { Float(8 + $0) }
            #expect(machine.row.map(\.shape.y) == row + row)
            // From the outer ends inward, the same on either side, and never into the lamps of the bar.
            let places = machine.row.prefix(row.count).map(\.box.x)
            #expect(
                places == places.sorted()
                    && machine.row.dropFirst(row.count).map(\.box.x)
                        == places.map { 2 * plate.row.middle.x - $0 }
            )
            #expect(places.last! < machine.sockets[0].box.x - machine.sockets[0].box.z - 0.01)
        }
    }

    /// 0 VU is where a needle stands at 71% of the way to +3, and the marks go up from left to right.
    @Test func theScaleIsThatOfAnInstrument() {
        #expect(abs(MeterBridge.deflection(0) - 0.7079) < 0.001)
        #expect(MeterBridge.deflection(3) == 1)
        let marks = Engraving.marks.map { MeterBridge.deflection($0.vu) }
        #expect(marks == marks.sorted() && marks.first! > 0.05)
    }
}
