import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

nonisolated final class Kit {
    let dev = MTLCreateSystemDefaultDevice()!
    let q: MTLCommandQueue
    let lib: MTLLibrary
    var rp: [String: MTLRenderPipelineState] = [:], cp: [String: MTLComputePipelineState] = [:]
    var cmd: MTLCommandBuffer!
    var u = U()
    let W: Int, H: Int
    let hist: MTLTexture, wave: MTLTexture, xy: MTLBuffer
    var bands = [Float](repeating: 0, count: 64)
    var histRow = -1
    var xyGain: Float = 0
    static let hdr = MTLPixelFormat.rgba16Float
    init(source: String, w: Int, h: Int) throws {
        q = dev.makeCommandQueue()!
        W = w
        H = h
        let o = MTLCompileOptions()
        o.mathMode = .fast
        lib = try dev.makeLibrary(source: source, options: o)
        func t(_ w: Int, _ h: Int) -> MTLTextureDescriptor {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            return d
        }
        hist = dev.makeTexture(descriptor: t(64, 512))!
        wave = dev.makeTexture(descriptor: t(1024, 2))!
        xy = dev.makeBuffer(length: 4096 * 8, options: .storageModeShared)!
        let z = [Float](repeating: 0, count: 64 * 512)
        hist.replace(region: MTLRegionMake2D(0, 0, 64, 512), mipmapLevel: 0, withBytes: z, bytesPerRow: 256)
    }
    func tex(_ w: Int, _ h: Int, _ f: MTLPixelFormat = Kit.hdr, d: Int = 1) -> MTLTexture {
        let t = MTLTextureDescriptor()
        t.pixelFormat = f
        t.width = w
        t.height = h
        t.depth = d
        t.textureType = d > 1 ? .type3D : .type2D
        t.usage = d > 1 ? [.shaderRead, .shaderWrite] : [.shaderRead, .shaderWrite, .renderTarget]
        t.storageMode = .private
        let x = dev.makeTexture(descriptor: t)!
        if d == 1 {
            let c = q.makeCommandBuffer()!
            let p = MTLRenderPassDescriptor()
            p.colorAttachments[0].texture = x
            p.colorAttachments[0].loadAction = .clear
            p.colorAttachments[0].storeAction = .store
            p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            c.makeRenderCommandEncoder(descriptor: p)!.endEncoding()
            c.commit()
        }
        return x
    }
    func buf(_ n: Int) -> MTLBuffer {
        let b = dev.makeBuffer(length: n, options: .storageModeShared)!
        memset(b.contents(), 0, n)
        return b
    }
    func feed(_ s: Song, _ t: Double) {
        u = s.uniforms(t)
        u.w = Float(W)
        u.h = Float(H)
        let k = min(max(Int(t * 60), 0), s.bands.count - 1)
        bands = s.bands[k]
        let row = Int(floor(Double(u.beats) * 16))
        if histRow < 0 { histRow = row - 1 }
        while histRow < row {
            histRow += 1
            hist.replace(
                region: MTLRegionMake2D(0, ((histRow % 512) + 512) % 512, 64, 1), mipmapLevel: 0,
                withBytes: bands, bytesPerRow: 256)
        }
        let e = min(max(Int(t * s.sr), 4096), s.L.count - 1)
        s.L.withUnsafeBufferPointer {
            wave.replace(
                region: MTLRegionMake2D(0, 0, 1024, 1), mipmapLevel: 0, withBytes: $0.baseAddress! + e - 1024,
                bytesPerRow: 4096)
        }
        s.R.withUnsafeBufferPointer {
            wave.replace(
                region: MTLRegionMake2D(0, 1, 1024, 1), mipmapLevel: 0, withBytes: $0.baseAddress! + e - 1024,
                bytesPerRow: 4096)
        }
        let p = xy.contents().bindMemory(to: SIMD2<Float>.self, capacity: 4096)
        var pw: Float = 0
        for i in stride(from: 0, to: 4096, by: 8) {
            let l = s.L[e - 4096 + i]
            let r = s.R[e - 4096 + i]
            pw += l * l + r * r
        }
        let g = 0.34 / max((pw / 512).squareRoot(), 0.03)
        // As fast as this, or a kick between two beats moves the trace more than the beat does.
        xyGain += (g - xyGain) * (xyGain == 0 ? 1 : 0.2)
        for i in 0..<4096 { p[i] = SIMD2(s.L[e - 4096 + i], s.R[e - 4096 + i]) * xyGain }
    }
    func fs(
        _ f: String, to t: MTLTexture, _ ins: [MTLTexture] = [], bufs: [MTLBuffer] = [], add: Bool = false,
        clear: Bool = true
    ) { draw("vsFull", f, to: t, n: 3, ins, bufs: bufs, add: add, clear: clear) }
    func draw(
        _ v: String, _ f: String, to t: MTLTexture, n: Int, inst: Int = 1, _ ins: [MTLTexture] = [],
        bufs: [MTLBuffer] = [], prim: MTLPrimitiveType = .triangle, add: Bool = false, clear: Bool = true,
        alpha: Bool = false, depth: MTLTexture? = nil
    ) {
        let key = "\(v)|\(f)|\(t.pixelFormat.rawValue)|\(add)|\(alpha)|\(depth != nil)"
        if rp[key] == nil {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = lib.makeFunction(name: f)
            let c = d.colorAttachments[0]!
            c.pixelFormat = t.pixelFormat
            if add || alpha {
                c.isBlendingEnabled = true
                c.sourceRGBBlendFactor = add ? .one : .sourceAlpha
                c.destinationRGBBlendFactor = add ? .one : .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = add ? .one : .oneMinusSourceAlpha
            }
            if depth != nil { d.depthAttachmentPixelFormat = .depth32Float }
            rp[key] = try! dev.makeRenderPipelineState(descriptor: d)
        }
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = t
        p.colorAttachments[0].loadAction = clear ? .clear : .load
        p.colorAttachments[0].storeAction = .store
        p.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
        if let depth {
            p.depthAttachment.texture = depth
            p.depthAttachment.loadAction = .clear
            p.depthAttachment.clearDepth = 1
            p.depthAttachment.storeAction = .dontCare
        }
        let e = cmd.makeRenderCommandEncoder(descriptor: p)!
        e.setRenderPipelineState(rp[key]!)
        if depth != nil {
            let dd = MTLDepthStencilDescriptor()
            dd.depthCompareFunction = .less
            dd.isDepthWriteEnabled = true
            e.setDepthStencilState(dev.makeDepthStencilState(descriptor: dd)!)
        }
        e.setVertexBytes(&u, length: MemoryLayout<U>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<U>.stride, index: 0)
        e.setVertexBytes(bands, length: 256, index: 1)
        e.setFragmentBytes(bands, length: 256, index: 1)
        for (i, b) in bufs.enumerated() {
            e.setVertexBuffer(b, offset: 0, index: 2 + i)
            e.setFragmentBuffer(b, offset: 0, index: 2 + i)
        }
        for (i, x) in ins.enumerated() {
            e.setVertexTexture(x, index: i)
            e.setFragmentTexture(x, index: i)
        }
        e.drawPrimitives(type: prim, vertexStart: 0, vertexCount: n, instanceCount: inst)
        e.endEncoding()
    }
    func cs(_ f: String, _ t: [MTLTexture] = [], bufs: [MTLBuffer] = [], _ x: Int, _ y: Int = 1, _ z: Int = 1)
    {
        if cp[f] == nil { cp[f] = try! dev.makeComputePipelineState(function: lib.makeFunction(name: f)!) }
        let p = cp[f]!
        let e = cmd.makeComputeCommandEncoder()!
        e.setComputePipelineState(p)
        e.setBytes(&u, length: MemoryLayout<U>.stride, index: 0)
        e.setBytes(bands, length: 256, index: 1)
        for (i, b) in bufs.enumerated() { e.setBuffer(b, offset: 0, index: 2 + i) }
        for (i, a) in t.enumerated() { e.setTexture(a, index: i) }
        let w = p.threadExecutionWidth
        let h = p.maxTotalThreadsPerThreadgroup / w
        e.dispatchThreads(
            MTLSizeMake(x, y, z),
            threadsPerThreadgroup: y == 1
                ? MTLSizeMake(min(x, p.maxTotalThreadsPerThreadgroup), 1, 1)
                : (z > 1 ? MTLSizeMake(4, 4, 4) : MTLSizeMake(min(w, x), min(h, y), 1)))
        e.endEncoding()
    }
    // bloom + tone map
    var mips: [MTLTexture] = [], ups: [MTLTexture] = []
    lazy var out: MTLTexture = {
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb, width: W, height: H, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .shared
        return dev.makeTexture(descriptor: d)!
    }()
    func post(_ x: MTLTexture, bloom: Bool = true) {
        if mips.isEmpty {
            var w = W / 2
            var h = H / 2
            for _ in 0..<6 {
                mips.append(tex(w, h, .rg11b10Float))
                ups.append(tex(w, h, .rg11b10Float))
                w = max(w / 2, 1)
                h = max(h / 2, 1)
            }
        }
        if bloom {
            fs("fsDown", to: mips[0], [x])
            for i in 1..<6 { fs("fsDown", to: mips[i], [mips[i - 1]]) }
            fs("fsUp", to: ups[4], [mips[5], mips[4]])
            for i in stride(from: 3, through: 0, by: -1) { fs("fsUp", to: ups[i], [ups[i + 1], mips[i]]) }
        }
        fs(bloom ? "fsPost" : "fsPostFlat", to: out, [x, ups[0]])
    }
    func save(_ path: String) {
        var d = [UInt8](repeating: 0, count: W * H * 4)
        out.getBytes(&d, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let i = d.withUnsafeMutableBytes {
            CGContext(
                data: $0.baseAddress, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
                .makeImage()!
        }
        let o = CGImageDestinationCreateWithURL(
            URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(o, i, nil)
        CGImageDestinationFinalize(o)
    }
}
