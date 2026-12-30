import Foundation
import Metal
import Testing

@testable import Synesthia

/// Asks the GPU what a function in Shared.h says. That file has no entry points, and nothing in the
/// app would notice if one of its helpers were wrong, so this compiles it with a small kernel around the question.
/// It can do the same with the functions of a visualizer, whichever of the two headers that includes.
@MainActor
enum SharedShader {
    /// A visualizer's `.metal` file, and the struct that it gets from the host beside the uniforms: one for every
    /// question, or the same one for all of them.
    struct File {
        let name: String
        let type: String
        let count: Int
        let bytes: [UInt8]

        init<Value: BitwiseCopyable>(_ name: String, _ type: String, _ values: [Value]) {
            (self.name, self.type, count) = (name, type, values.count)
            bytes = values.withUnsafeBytes { Array($0) }
        }
    }

    /// The value of a Metal expression of four floats for each of the questions. It can use `u`, the uniforms, and
    /// `x`, a number. `past`, `wave`, `stereo` and `now` are those of `music`, and `f` is the struct of `file`.
    static func answers(
        _ expression: String, _ questions: [(u: VizUniforms, x: Float)], music: MusicTextures? = nil,
        in file: File? = nil
    ) throws -> [SIMD4<Float>] {
        let context = try #require(MetalRenderContext.shared)
        let music = try music ?? MusicTextures(device: context.device)
        let folder = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers")
        // They aren't headers here, and most of their functions have nobody to call them.
        func header(_ name: String) throws -> String {
            try String(contentsOf: folder.appending(path: name), encoding: .utf8)
                .replacing("#pragma once", with: "")
        }
        var shaders = try header("Shared.h")
        if let file {
            let own = try String(contentsOf: folder.appending(path: file.name), encoding: .utf8)
            try #require(own.contains("#include \"Shared.h\""))
            shaders = try own.replacing("#include \"Shared.h\"", with: shaders)
                .replacing("#include \"MildRed.h\"", with: header("MildRed.h"))
        }
        let source =
            "#pragma clang diagnostic ignored \"-Wunused-function\"\n" + shaders + """

                kernel void ask(constant VizUniforms* uniforms [[buffer(0)]], constant float* numbers [[buffer(1)]],
                                device float4* answers [[buffer(2)]], constant float& now [[buffer(3)]],
                                constant \(file?.type ?? "float")* structs [[buffer(4)]],
                                texture2d<float> past [[texture(0)]], texture2d<float> wave [[texture(1)]],
                                texture2d<float> stereo [[texture(2)]],
                                uint index [[thread_position_in_grid]]) {
                    constant VizUniforms& u [[maybe_unused]] = uniforms[index];
                    constant auto& f [[maybe_unused]] = structs[index % \(file?.count ?? 1)];
                    float x [[maybe_unused]] = numbers[index];
                    answers[index] = \(expression);
                }
                """
        let pipeline = try pipeline(source, context.device)
        let (uniforms, numbers) = (questions.map(\.u), questions.map(\.x))
        let answers = try #require(
            context.device.makeBuffer(length: questions.count * MemoryLayout<SIMD4<Float>>.stride))
        let commands = try #require(context.queue.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(try buffer(uniforms, context.device), offset: 0, index: 0)
        encoder.setBuffer(try buffer(numbers, context.device), offset: 0, index: 1)
        encoder.setBuffer(answers, offset: 0, index: 2)
        encoder.setBuffer(try buffer([music.now], context.device), offset: 0, index: 3)
        encoder.setBuffer(try buffer(file?.bytes ?? [0, 0, 0, 0], context.device), offset: 0, index: 4)
        encoder.setTexture(music.past, index: 0)
        encoder.setTexture(music.wave, index: 1)
        encoder.setTexture(music.stereo, index: 2)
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

    /// A test asks the same for every one of its cases, and to compile a visualizer takes longer than all its answers.
    private static func pipeline(_ source: String, _ device: MTLDevice) throws -> MTLComputePipelineState {
        if let known = pipelines[source] { return known }
        let library = try device.makeLibrary(source: source, options: nil)
        let ask = try #require(library.makeFunction(name: "ask"))
        let pipeline = try device.makeComputePipelineState(function: ask)
        pipelines[source] = pipeline
        return pipeline
    }

    private static var pipelines: [String: MTLComputePipelineState] = [:]

    private static func buffer<Value>(_ values: [Value], _ device: MTLDevice) throws -> MTLBuffer {
        try #require(
            values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) })
    }
}
