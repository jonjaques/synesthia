import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// What MildRed.h makes of a color. The visualizers that call it rely on no red being a pure one, whatever Palette
/// or cover it comes from, so that is asked of the GPU for all kinds of colors and not of a few pictures.
@MainActor
@Suite(.takesTurns)
struct MildRedTests {
    /// Each channel from black to full, in smaller steps where it is dark. There a square is furthest from what a
    /// display makes of a number.
    private static let colors: [SIMD4<Float>] = {
        let steps = (Array(stride(from: 0, to: 48, by: 6)) + Array(stride(from: 48, through: 255, by: 9)))
            .map { Float($0) / 255 }
        return steps.flatMap { red in
            steps.flatMap { green in steps.map { blue in SIMD4(red, green, blue, 0) } }
        }
    }()

    /// Whichever side it leans to, and that may be more or less than its color says.
    @Test(arguments: [-0.5, -0.1, 0, 0.3])
    func noRedIsAPureOne(lean: Float) throws {
        let colors = Self.colors.map { $0 + SIMD4(0, 0, 0, lean) }
        let pure = zip(colors, try mildReds(of: colors)).filter { _, mild in
            // as a display shows it, in 255 steps
            let light = Self.light((mild * 255).rounded(.toNearestOrAwayFromZero) / 255)
            return mild.x > 0.02 && light.x / light.sum() >= 0.8
        }
        #expect(pure.isEmpty, "\(pure.count) of them, such as \(String(describing: pure.first))")
    }

    @Test func everyOtherColorStaysAsItIs() throws {
        let changed = zip(Self.colors, try mildReds(of: Self.colors)).filter { color, mild in
            // Among the dark ones, some that aren't quite pure change too, for the sake of the others.
            let light = Self.light(color)
            let isOther = color.x == 0 || light.x / light.sum() < (color.x < 0.4 ? 0.5 : 0.72)
            // A pure red only gets something added, so nothing gets darker.
            let more = mild - color
            return isOther ? simd_length(more) > 1e-3 : abs(more.x) > 1e-3 || more.min() < -1e-3
        }
        #expect(changed.isEmpty, "\(changed.count) of them, such as \(String(describing: changed.first))")
    }

    /// The last number is what green has more than blue before the tone curve.
    @Test func aRedTurnsToTheSideItLeansTo() throws {
        let sides = try mildReds(of: [SIMD4(1, 0, 0, 0.3), SIMD4(1, 0, 0, -0.5)])
        #expect(sides[0].y > 0.5 && sides[0].z < 0.15, "orange, but is \(sides[0])")
        #expect(sides[1].z > 0.5 && sides[1].y < 0.15, "pink, but is \(sides[1])")
    }

    /// A picture can be made in two steps, with the second one starting from what is there. If the first color changed
    /// again, the part with nothing to add would show.
    @Test(arguments: [0.1, 0.4, 1] as [Float])
    func theSecondTimeNothingChanges(strictness: Float) throws {
        let once = try mildReds(of: Self.colors, strictness)
        let changed = zip(once, try mildReds(of: once, strictness)).filter {
            simd_reduce_max(abs($0 - $1)) > 2e-3
        }
        #expect(changed.isEmpty, "\(changed.count) of them, such as \(String(describing: changed.first))")
    }

    /// Light on Aurora's finished sky, which is how its crests and stars get there. One that has none of it at its edge
    /// left the sky as it was only where that wasn't red, so ribbons had a band along them and stars a square around.
    @Test func inAuroraNoLightChangesNothing() throws {
        // As the field has them, mild already, and never quite white.
        let skies = Self.colors.map { min($0, SIMD4(repeating: 0.98)) }
        let answers = try SharedShader.answers(
            "float4(auroraOver(half3(0.0h), auroraMild(half3(f.rgb), half3(f.rgb))))",
            skies.map { _ in (VizUniforms(), 0) },
            in: SharedShader.File("Aurora.metal", "float4", skies))
        #expect(answers.allSatisfy { $0 == .zero })
    }

    /// Of light, as the display makes it of an encoded color.
    private static func light(_ color: SIMD4<Float>) -> SIMD3<Float> {
        func light(_ value: Float) -> Float {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(light(color.x), light(color.y), light(color.z))
    }

    /// Each question is a color and how much more green than blue there was in it before the tone curve.
    private func mildReds(of questions: [SIMD4<Float>], _ strictness: Float = 1) throws -> [SIMD4<Float>] {
        let device = try #require(MetalRenderContext.shared).device
        let header = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers/MildRed.h")
        // It isn't a header here.
        let source =
            try String(contentsOf: header, encoding: .utf8).replacing("#pragma once", with: "") + """

                kernel void ask(constant float4* questions [[buffer(0)]], device float4* answers [[buffer(1)]],
                                uint index [[thread_position_in_grid]]) {
                    float4 q = questions[index];
                    half3 color = half3(q.rgb), light = color + half3(0.0h, half(q.w), 0.0h);
                    answers[index] = float4(float3(mildRed(color, light, \(strictness))), 0);
                }
                """
        let library = try device.makeLibrary(source: source, options: nil)
        let pipeline = try device.makeComputePipelineState(
            function: #require(library.makeFunction(name: "ask")))
        let length = questions.count * MemoryLayout<SIMD4<Float>>.stride
        let answers = try #require(device.makeBuffer(length: length))
        let commands = try #require(MetalRenderContext.shared?.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(device.makeBuffer(bytes: questions, length: length), offset: 0, index: 0)
        encoder.setBuffer(answers, offset: 0, index: 1)
        encoder.dispatchThreads(
            MTLSize(width: questions.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        let pointer = answers.contents().bindMemory(to: SIMD4<Float>.self, capacity: questions.count)
        return Array(UnsafeBufferPointer(start: pointer, count: questions.count))
    }
}
