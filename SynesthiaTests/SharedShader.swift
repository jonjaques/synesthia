import Foundation
import Metal
import Testing

@testable import Synesthia

/// Asks the GPU what a function in Shared.h says. That file has no entry points, and nothing in the
/// app would notice if one of its helpers were wrong, so this compiles it with a small kernel around the question.
@MainActor
enum SharedShader {
    /// The value of a Metal expression of four floats for each of the questions. It can use `u`, the uniforms, and
    /// `x`, a number.
    static func answers(
        _ expression: String, _ questions: [(u: VizUniforms, x: Float)]
    ) throws -> [SIMD4<Float>] {
        let context = try #require(MetalRenderContext.shared)
        let header = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers/Shared.h")
        // It isn't a header here, and most of its functions have nobody to call them.
        let shared = try String(contentsOf: header, encoding: .utf8).replacing("#pragma once", with: "")
        let source =
            "#pragma clang diagnostic ignored \"-Wunused-function\"\n" + shared + """

                kernel void ask(constant VizUniforms* uniforms [[buffer(0)]], constant float* numbers [[buffer(1)]],
                                device float4* answers [[buffer(2)]], uint index [[thread_position_in_grid]]) {
                    constant VizUniforms& u = uniforms[index];
                    float x [[maybe_unused]] = numbers[index];
                    answers[index] = \(expression);
                }
                """
        let library = try context.device.makeLibrary(source: source, options: nil)
        let pipeline = try context.device.makeComputePipelineState(
            function: #require(library.makeFunction(name: "ask")))
        let (uniforms, numbers) = (questions.map(\.u), questions.map(\.x))
        let answers = try #require(
            context.device.makeBuffer(length: questions.count * MemoryLayout<SIMD4<Float>>.stride))
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(try buffer(uniforms, context.device), offset: 0, index: 0)
        encoder.setBuffer(try buffer(numbers, context.device), offset: 0, index: 1)
        encoder.setBuffer(answers, offset: 0, index: 2)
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

    private static func buffer<Value>(_ values: [Value], _ device: MTLDevice) throws -> MTLBuffer {
        try #require(
            values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
    }
}
