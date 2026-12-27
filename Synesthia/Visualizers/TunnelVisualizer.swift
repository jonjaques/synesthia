import Foundation
import Metal
import simd

/// A flight through a winding cave whose geometry *is* the music: the tunnel's
/// bends genuinely occlude — the far end disappears behind the curve of the
/// wall and you never see the end (the old Mac tunnel-screensaver move, done
/// with actual depth). Each angular lane of the wall reads one spectrum band
/// (bass at the floor, treble overhead, mirror-folded so there is no seam)
/// and loud bands bulge the rock inward; bass swells the bore, spiral ridges
/// corkscrew past with the low-mids, the waveform rings the tube, and every
/// beat sends a ring of light down the tunnel. Crevice glow
/// from a march's iteration count lights the rock, volumetric steam fills
/// the bore with the mids and vocals, and the exposure of the whole scene
/// breathes with the track's loudness (tricks borrowed from the demoscene
/// "Sailing Beyond" hyper-tunnel).
///
/// The wall is a radius for every angle and depth, which makes it a texture.
/// Kernels carve that texture and light every texel of it by marching from the
/// camera, and then the wall is drawn as an ordinary mesh with a depth buffer.
/// Only that last step costs more on a larger canvas, and it does little more
/// per pixel than look up two textures. The comment at the top of Tunnel.metal
/// walks through the kernels.
///
/// This class owns the passes. `TunnelFlight` knows where the camera is,
/// `TunnelRock` which rock has to be carved for that, and `TunnelMesh` lays out
/// the triangles.
final class TunnelVisualizer: Visualizer {
    /// Shader slots for this visualizer's options, mirroring the `kTunnel…`
    /// constants in Tunnel.metal. There is none for Twist, which only
    /// `TunnelFlight` reads.
    enum Opt {
        static let twist = 0
        static let glow = 1
        static let bend = 2
        static let pulse = 3
        static let ripple = 4
        static let fog = 5
    }

    static let descriptor = VisualizerDescriptor(
        id: "tunnel",
        name: "Spectrum Tunnel",
        tagline: "Fly through a winding cave the music carves as you go",
        energy: 0.4...1, isBright: true,
        options: [
            VisualizerOption(
                id: "twist", name: "Twist", range: 0.0...3.0, defaultValue: 1.0, slot: Opt.twist),
            VisualizerOption(id: "glow", name: "Glow", range: 0.3...2.5, defaultValue: 1.0, slot: Opt.glow),
            VisualizerOption(id: "bend", name: "Bend", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.bend),
            VisualizerOption(
                id: "pulse", name: "Pulse", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.pulse),
            VisualizerOption(
                id: "ripple", name: "Ripple", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.ripple),
            VisualizerOption(id: "fog", name: "Fog", range: 0.0...2.0, defaultValue: 1.0, slot: Opt.fog),
        ],
        make: { try Pipelines(device: $0, library: $1, pixelFormat: $2) })

    // MARK: - The wall's layout

    /// Texels of the wall at its finest level.
    nonisolated static let columns = 512
    nonisolated static let rows = 1360
    /// The rows where the wall moves on to a coarser level, and where it ends.
    nonisolated static let levelRows = [0, 368, 720, rows]
    /// From `nearRow` on, the wall's rows are half as deep as the rock's for as
    /// long as it takes to cover `nearDepth` rows of rock. From `breakRow` on
    /// they are twice as deep.
    nonisolated static let nearRow = 32
    nonisolated static let nearDepth = 96
    nonisolated static let breakRow = 560

    /// The numbers the wall and the rock are laid out by, for the function
    /// constants of these names in Tunnel.metal.
    private nonisolated static let layout: [String: Float] = [
        "kTunnelRowsPerUnit": Float(TunnelFlight.rowsPerUnit), "kTunnelRing": Float(TunnelRock.ring),
        "kTunnelColumns": Float(columns), "kTunnelRows": Float(rows),
        "kTunnelNear": Float(nearRow), "kTunnelNearDepth": Float(nearDepth), "kTunnelBreak": Float(breakRow),
        "kTunnelMiddle": Float(levelRows[1]), "kTunnelFar": Float(levelRows[2]),
    ]

    /// Depth in rows of rock at a row of the wall, fractions included: the same
    /// as `tunnelDepth` in Tunnel.metal.
    nonisolated static func depth(atRow row: Double) -> Double {
        row - 0.5 * min(max(row - Double(nearRow), 0), Double(2 * nearDepth)) + max(row - Double(breakRow), 0)
    }

    /// One mip level of the wall over the rows that use it. Mirrored by
    /// `TunnelSection` in Tunnel.metal.
    nonisolated struct Section {
        /// The mip level; each has half the columns and half the rows.
        var shift: UInt32
        /// The rows it covers, counted at that level: every row that a ring of
        /// the mesh can end up on, and one more at either end for filtering to
        /// reach.
        var first: UInt32
        var rows: UInt32
        /// Where its entries start in the tables of columns and of rows.
        var column: UInt32
        var row: UInt32

        var columns: Int { TunnelVisualizer.columns >> Int(shift) }
    }

    /// The three parts of the wall, near to far, and the steam map, which
    /// covers all of it.
    nonisolated static let sections: [Section] = {
        let spans: [(shift: UInt32, first: UInt32, end: UInt32)] = [
            (0, 0, 369), (1, 183, 361), (2, 178, 340), (4, 0, 85),
        ]
        var sections: [Section] = []
        var column: UInt32 = 0
        var row: UInt32 = 0
        for span in spans {
            let section = Section(
                shift: span.shift, first: span.first, rows: span.end - span.first, column: column, row: row)
            sections.append(section)
            column += UInt32(section.columns)
            row += section.rows
        }
        return sections
    }()

    /// Bytes per entry of the tables only the GPU sees. Tunnel.metal asserts
    /// the same sizes for `TunnelLook`, `TunnelColumn` and `TunnelRow`.
    nonisolated static let lookStride = 88
    nonisolated static let columnStride = 32
    nonisolated static let rowStride = 40

    // MARK: - Resources

    /// Buffer indices from 3 up; `setInputs` takes the first three.
    private enum Binding {
        static let frame = 3
        static let columns = 4
        static let rows = 5
        static let sections = 6
        static let look = 7
        /// The vertex function's.
        static let grid = 4
    }

    private nonisolated static let depthFormat = MTLPixelFormat.depth32Float

    nonisolated struct Pipelines: VisualizerPipelines {
        fileprivate let lattice, rock, look, columns, rows, line: MTLComputePipelineState
        fileprivate let wall, steam, light: MTLComputePipelineState
        fileprivate let mesh: MTLRenderPipelineState
        fileprivate let nearest: MTLDepthStencilState
        fileprivate let pixelFormat: MTLPixelFormat

        init(device: MTLDevice, library: MTLLibrary, pixelFormat: MTLPixelFormat) throws {
            self.pixelFormat = pixelFormat
            let constants = MTLFunctionConstantValues()
            for (name, value) in TunnelVisualizer.layout {
                withUnsafeBytes(of: value) {
                    constants.setConstantValue($0.baseAddress!, type: .float, withName: name)
                }
            }
            func function(_ name: String) throws -> MTLFunction {
                try library.makeFunction(name: name, constantValues: constants)
            }
            func kernel(_ name: String) throws -> MTLComputePipelineState {
                try device.makeComputePipelineState(function: function(name))
            }
            lattice = try kernel("tunnelLattice")
            rock = try kernel("tunnelRock")
            look = try kernel("tunnelLook")
            columns = try kernel("tunnelColumns")
            rows = try kernel("tunnelRows")
            line = try kernel("tunnelLine")
            wall = try kernel("tunnelWall")
            steam = try kernel("tunnelSteam")
            light = try kernel("tunnelLight")

            let draw = MTLRenderPipelineDescriptor()
            draw.label = "tunnelFragment"
            draw.vertexFunction = try function("tunnelVertex")
            draw.fragmentFunction = try function("tunnelFragment")
            draw.colorAttachments[0].pixelFormat = pixelFormat
            draw.depthAttachmentPixelFormat = TunnelVisualizer.depthFormat
            draw.rasterSampleCount = TunnelVisualizer.samples
            mesh = try device.makeRenderPipelineState(descriptor: draw)
            // Nearer is greater, which spreads a float's precision evenly over
            // the length of the tunnel.
            let depth = MTLDepthStencilDescriptor()
            depth.depthCompareFunction = .greater
            depth.isDepthWriteEnabled = true
            nearest = try TunnelVisualizer.made(
                device.makeDepthStencilState(descriptor: depth), "depth state")
        }

        func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer {
            try TunnelVisualizer(self, device: device, width: width, height: height)
        }
    }

    private let device: MTLDevice
    private let pipelines: Pipelines

    // Written once.
    private nonisolated(unsafe) let lattice: MTLTexture
    private nonisolated(unsafe) let grid, indices: MTLBuffer
    /// The range of `indices` that draws each section.
    private let draws: [Range<Int>]
    private var hasLattice = false

    // Written a stretch at a time, one of each per section.
    private nonisolated(unsafe) let crags, strata: [MTLTexture]
    private var rock = TunnelRock()

    // Written every frame.
    private nonisolated(unsafe) let look, columnTable, rowTable: MTLBuffer
    private nonisolated(unsafe) let line, wall, steam: MTLTexture
    private nonisolated(unsafe) let wallLevels, colors, counts: [MTLTexture]

    /// The wall's mesh needs only the wall, and the light on it is the longest
    /// kernel, so the vertices can be done by the time the light is. Metal's
    /// own hazard tracking won't have that — it holds the whole render pass
    /// back until every texture it reads is finished — so the resources that
    /// are written every frame are untracked and these say what waits for what.
    ///
    /// `shaped`: the tables, the wall and the steam are written, or the
    /// vertices are done with them. `lit`: the same for the light and the
    /// pixels. `read`: the light is done with what `shaped` covers.
    private let shaped, lit, read: MTLFence

    /// Samples per pixel of the mesh pass. Two are enough to take the stairs
    /// off the silhouettes.
    private nonisolated static let samples = 2
    /// What the mesh pass draws into, before the samples are averaged onto the
    /// canvas.
    private nonisolated(unsafe) var depthTarget, colorTarget: MTLTexture?

    private var flight = TunnelFlight()
    private var afterglow = Afterglow()

    private nonisolated static func made<Resource>(_ resource: Resource?, _ what: String) throws -> Resource {
        guard let resource else { throw VisualizerError.allocationFailed("the tunnel's \(what)") }
        return resource
    }

    private nonisolated init(_ pipelines: Pipelines, device: MTLDevice, width: Int, height: Int) throws {
        self.device = device
        self.pipelines = pipelines
        shaped = try Self.made(device.makeFence(), "fences")
        lit = try Self.made(device.makeFence(), "fences")
        read = try Self.made(device.makeFence(), "fences")

        func texture(
            _ what: String, _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ depth: Int = 1,
            levels: Int = 1, tracked: Bool = false
        ) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = depth > 1 ? .type3D : .type2D
            descriptor.pixelFormat = format
            descriptor.width = width
            descriptor.height = height
            descriptor.depth = depth
            descriptor.mipmapLevelCount = levels
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = .private
            descriptor.hazardTrackingMode = tracked ? .tracked : .untracked
            let texture = try Self.made(device.makeTexture(descriptor: descriptor), what)
            texture.label = "Tunnel \(what)"
            return texture
        }
        let parts = Self.sections.dropLast()
        lattice = try texture("lattice", .r8Unorm, 64, 64, 64, tracked: true)
        let ring = TunnelRock.ring
        crags = try parts.map { try texture("crags", .r16Unorm, $0.columns, ring, tracked: true) }
        strata = try parts.map { try texture("strata", .r16Unorm, $0.columns, ring, tracked: true) }
        line = try texture("centerline", .rg16Snorm, Self.rows / 2, 1)
        let wall = try texture("wall", .r16Unorm, Self.columns, Self.rows, levels: parts.count)
        self.wall = wall
        wallLevels = try parts.indices.map { level in
            try Self.made(
                wall.makeTextureView(
                    pixelFormat: wall.pixelFormat, textureType: .type2D,
                    levels: level..<level + 1, slices: 0..<1), "wall")
        }
        colors = try parts.map { try texture("color", .rgba16Float, $0.columns, Int($0.rows)) }
        counts = try parts.map { try texture("counts", .rgba16Float, $0.columns, Int($0.rows)) }
        let map = Self.sections[parts.count]
        steam = try texture("steam", .rg16Unorm, map.columns, Int(map.rows))

        func table(_ what: String, _ length: Int) throws -> MTLBuffer {
            let buffer = try Self.made(
                device.makeBuffer(
                    length: length, options: [.storageModePrivate, .hazardTrackingModeUntracked]), what)
            buffer.label = "Tunnel \(what)"
            return buffer
        }
        look = try table("look", Self.lookStride)
        columnTable = try table("columns", (Int(map.column) + map.columns) * Self.columnStride)
        rowTable = try table("rows", Int(map.row + map.rows) * Self.rowStride)
        depthTarget = Self.attachment(Self.depthFormat, width, height, device)
        colorTarget = Self.attachment(pipelines.pixelFormat, width, height, device)

        let mesh = TunnelMesh()
        draws = mesh.parts
        grid = try Self.made(
            device.makeBuffer(
                bytes: mesh.points, length: mesh.points.count * MemoryLayout<SIMD3<UInt16>>.stride), "mesh")
        indices = try Self.made(
            device.makeBuffer(
                bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt16>.stride), "mesh")
    }

    // MARK: - The frame

    func draw(_ frame: VisualizerFrame) {
        let commandBuffer = frame.commandBuffer
        // The wall is all there is to see here, so whatever lights it lights the whole picture.
        let (uniforms, snapshot) = afterglow.soften(frame)
        flight.advance(uniforms: uniforms)
        let place = flight.frame(uniforms: uniforms)

        let patches = rock.patches(at: Int(place.row), ripple: uniforms[parameter: Opt.ripple])
        if !patches.isEmpty { carve(commandBuffer, patches) }
        shape(commandBuffer, place, uniforms, snapshot)
        light(commandBuffer, place)

        // Last, because this blocks until Core Animation hands a drawable over.
        guard let picture = frame.target.texture() else { return }
        drawMesh(commandBuffer, place, uniforms, into: picture)
    }

    /// Fills in rows of the rock, and with the first of them the lattice, which
    /// never changes.
    private func carve(_ commandBuffer: MTLCommandBuffer, _ patches: [TunnelRock.Patch]) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder(dispatchType: .concurrent) else {
            rock = TunnelRock()
            return
        }
        encoder.label = "Tunnel rock"
        if !hasLattice {
            encoder.setTexture(lattice, index: 0)
            encoder.setComputePipelineState(pipelines.lattice)
            encoder.dispatchThreads(
                MTLSize(width: lattice.width, height: lattice.height, depth: lattice.depth),
                threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 8))
            hasLattice = true
        }
        for patch in patches {
            let level = Int(patch.shift)
            encoder.setBytes(of: patch, index: 0)
            encoder.setTextures([crags[level], strata[level]], range: 0..<2)
            encoder.dispatch(pipelines.rock, width: crags[level].width, height: Int(patch.rows))
        }
        encoder.endEncoding()
    }

    /// Carves the wall out of this frame's audio, and fills the bore with
    /// steam.
    private func shape(
        _ commandBuffer: MTLCommandBuffer, _ frame: TunnelFlight.Frame,
        _ uniforms: VizUniforms, _ snapshot: AudioSnapshot
    ) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder(dispatchType: .concurrent) else { return }
        encoder.label = "Tunnel wall"
        encoder.waitForFence(shaped)
        encoder.waitForFence(read)

        encoder.setInputs(uniforms, snapshot)
        bindTables(encoder, frame)
        encoder.setBytes(of: Self.sections, index: Binding.sections)
        encoder.setTexture(line, index: 0)
        let map = Self.sections[wallLevels.count]
        encoder.dispatch(pipelines.look, width: 1)
        encoder.dispatch(pipelines.columns, width: Int(map.column) + map.columns)
        encoder.dispatch(pipelines.rows, width: Int(map.row + map.rows))
        encoder.dispatch(pipelines.line, width: line.width)
        encoder.memoryBarrier(scope: .buffers)

        encoder.setComputePipelineState(pipelines.wall)
        for (index, level) in wallLevels.enumerated() {
            encoder.setTextures([crags[index], level], range: 0..<2)
            dispatch(encoder, over: Self.sections[index])
        }
        encoder.setComputePipelineState(pipelines.steam)
        encoder.setTextures([lattice, steam], range: 0..<2)
        dispatch(encoder, over: map)

        encoder.updateFence(shaped)
        encoder.endEncoding()
    }

    /// Colors every texel of the wall.
    private func light(_ commandBuffer: MTLCommandBuffer, _ frame: TunnelFlight.Frame) {
        guard let encoder = commandBuffer.makeComputeCommandEncoder(dispatchType: .concurrent) else { return }
        encoder.label = "Tunnel light"
        encoder.waitForFence(shaped)
        encoder.waitForFence(lit)

        encoder.setComputePipelineState(pipelines.light)
        bindTables(encoder, frame)
        encoder.setTextures([wall, line, lattice, steam], range: 0..<4)
        for (index, level) in strata.enumerated() {
            encoder.setTextures([level, colors[index], counts[index]], range: 4..<7)
            dispatch(encoder, over: Self.sections[index])
        }

        encoder.updateFence(lit)
        encoder.updateFence(read)
        encoder.endEncoding()
    }

    private func drawMesh(
        _ commandBuffer: MTLCommandBuffer, _ frame: TunnelFlight.Frame, _ uniforms: VizUniforms,
        into target: MTLTexture
    ) {
        if depthTarget?.width != target.width || depthTarget?.height != target.height {
            depthTarget = Self.attachment(Self.depthFormat, target.width, target.height, device)
            colorTarget = Self.attachment(pipelines.pixelFormat, target.width, target.height, device)
        }
        guard let depthTarget, let colorTarget else { return }
        let pass = MTLRenderPassDescriptor.offscreen(
            [colorTarget], clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1))
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = depthTarget
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 0
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.label = "Tunnel mesh"
        encoder.waitForFence(shaped, before: .vertex)
        encoder.waitForFence(lit, before: .fragment)

        encoder.setRenderPipelineState(pipelines.mesh)
        encoder.setDepthStencilState(pipelines.nearest)
        encoder.setCullMode(.front)
        encoder.setVertexBytes(of: uniforms, index: 0)
        encoder.setVertexBytes(of: frame, index: Binding.frame)
        encoder.setVertexBuffer(grid, offset: 0, index: Binding.grid)
        encoder.setVertexTextures([wall, line], range: 0..<2)
        for (index, part) in draws.enumerated() {
            encoder.setVertexBytes(of: Self.sections[index], index: Binding.sections)
            encoder.setFragmentTextures([colors[index], counts[index]], range: 0..<2)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: part.count, indexType: .uint16,
                indexBuffer: indices, indexBufferOffset: part.lowerBound * MemoryLayout<UInt16>.stride)
        }

        encoder.updateFence(shaped, after: .vertex)
        encoder.updateFence(lit, after: .fragment)
        encoder.endEncoding()
    }

    private func bindTables(_ encoder: MTLComputeCommandEncoder, _ frame: TunnelFlight.Frame) {
        encoder.setBytes(of: frame, index: Binding.frame)
        encoder.setBuffer(columnTable, offset: 0, index: Binding.columns)
        encoder.setBuffer(rowTable, offset: 0, index: Binding.rows)
        encoder.setBuffer(look, offset: 0, index: Binding.look)
    }

    /// One thread per texel of a section. Neighbors march alike, and small
    /// square groups keep them together.
    private func dispatch(_ encoder: MTLComputeCommandEncoder, over section: Section) {
        encoder.setBytes(of: section, index: Binding.sections)
        encoder.dispatchThreads(
            MTLSize(width: section.columns, height: Int(section.rows), depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
    }

    /// A texture for the mesh pass to draw into. Nothing reads it once the pass is
    /// over, so it stays in tile memory. (An `OffscreenTarget` is for keeping.)
    private nonisolated static func attachment(
        _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ device: MTLDevice
    ) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor()
        descriptor.textureType = .type2DMultisample
        descriptor.sampleCount = Self.samples
        descriptor.pixelFormat = format
        descriptor.width = max(width, 1)
        descriptor.height = max(height, 1)
        descriptor.usage = .renderTarget
        descriptor.storageMode = .memoryless
        let texture = device.makeTexture(descriptor: descriptor)
        texture?.label = "Tunnel attachment"
        return texture
    }
}

/// The wall as triangles: rings of vertices around the bore, one per few rows
/// of the wall, and the bands of triangles between them.
///
/// Vertices carry no position. They name a point of the unrolled wall and
/// `tunnelVertex` looks up the radius there.
nonisolated struct TunnelMesh {
    /// Column, row, and how far the ring's rows of rock are apart where it has
    /// to be moved to stay on them (see `tunnelVertex`), else 0.
    private(set) var points: [SIMD3<UInt16>] = []
    private(set) var indices: [UInt16] = []
    /// The range of `indices` that draws each section of the wall.
    private(set) var parts: [Range<Int>] = []

    private struct Ring {
        var row: Int
        var columns: Int
        var span = 0
    }

    init() {
        // Fine enough that silhouettes come out as curves: a crag at arm's
        // length needs every column of the wall for that. From `breakRow` on
        // rows are two rows of rock deep, hence the spans of twice the spacing.
        let rows = TunnelVisualizer.rows, coarse = TunnelVisualizer.breakRow
        let middle = TunnelVisualizer.levelRows[1], far = TunnelVisualizer.levelRows[2]
        var rings = stride(from: 0, to: 224, by: 4).map { Ring(row: $0, columns: 512) }
        rings += stride(from: 224, to: middle, by: 4).map { Ring(row: $0, columns: 256) }
        rings += stride(from: middle, through: coarse, by: 8).map { Ring(row: $0, columns: 256) }
        rings += stride(from: coarse + 8, through: far, by: 8).map { Ring(row: $0, columns: 256, span: 16) }
        rings += stride(from: far + 16, to: rows, by: 16).map { Ring(row: $0, columns: 128, span: 32) }
        rings.append(Ring(row: rows, columns: 128))

        var starts: [Int] = []
        for ring in rings {
            starts.append(points.count)
            for column in 0...ring.columns {
                let across = column * TunnelVisualizer.columns / ring.columns
                points.append(SIMD3(UInt16(across), UInt16(ring.row), UInt16(ring.span)))
            }
        }

        for (from, to) in zip(TunnelVisualizer.levelRows, TunnelVisualizer.levelRows.dropFirst()) {
            let start = indices.count
            let bands = rings.indices.dropLast().filter { (from..<to).contains(rings[$0].row) }
            // Strips along the tunnel, narrow enough that a band's vertices
            // are still in the GPU's cache from the band before.
            let width = 16
            for strip in stride(from: 0, to: TunnelVisualizer.columns, by: width) {
                for band in bands {
                    let near = rings[band]
                    let far = rings[band + 1]
                    let step = TunnelVisualizer.columns / far.columns
                    let halves = near.columns / far.columns
                    for column in stride(from: strip, to: strip + width, by: step) {
                        let a = UInt16(starts[band] + column / step * halves)
                        let b = UInt16(starts[band + 1] + column / step)
                        if halves == 1 {
                            indices += [a, b, a + 1, b, b + 1, a + 1]
                        } else {
                            // two edges of the near ring meet one of the far
                            indices += [a, b, a + 1, a + 1, b, b + 1, a + 1, b + 1, a + 2]
                        }
                    }
                }
            }
            parts.append(start..<indices.count)
        }
    }
}

/// Which of the rock there is.
///
/// The rock never ends and never repeats: `tunnelRock` in Tunnel.metal can
/// carve any row of it from the row's number alone. What exists of it at any
/// time is what the wall needs to be carved from and a little more, in one
/// texture per section of the wall. Rows go around in it, so that the flight
/// writes over the ones it has left behind. This keeps track of which are
/// there, and says what to carve next.
nonisolated struct TunnelRock {
    /// Rows to carve, mirrored by `TunnelPatch` in Tunnel.metal.
    struct Patch: Equatable {
        /// The setting of the Ripple slider.
        var ripple: Float
        /// The mip level.
        var shift: UInt32
        /// The first row, counted at that level from where the flight set out…
        var first: Int32
        /// …and how many.
        var rows: UInt32
    }

    /// Rows in a texture.
    static let ring = 512
    /// Rows of the finest level carved ahead of the wall, so that there is only
    /// something to do on one frame in twenty or so.
    private static let stretch = 64

    /// The rows that each section of the wall reads, counted at its level from
    /// the row of rock the wall starts at. `tunnelRows` in Tunnel.metal reads
    /// the row above a texel's middle and the one below.
    static let windows: [Range<Int>] = {
        var windows: [Range<Int>] = []
        for section in TunnelVisualizer.sections.dropLast() {
            let texel = Double(1 << section.shift)
            let ends = [section.first, section.first + section.rows - 1].map { row in
                Int((TunnelVisualizer.depth(atRow: (Double(row) + 0.5) * texel) / texel - 0.5).rounded(.down))
            }
            windows.append(ends[0]..<ends[1] + 2)
        }
        return windows
    }()

    private var ripple: Float?
    /// The rows there are at each level.
    private var carved: [Range<Int>] = []

    /// What has to be carved before the wall can start at a row of rock.
    mutating func patches(at row: Int, ripple: Float) -> [Patch] {
        if self.ripple != ripple {
            self.ripple = ripple
            carved = Self.windows.map { _ in 0..<0 }
        }
        var patches: [Patch] = []
        for (level, window) in Self.windows.enumerated() {
            let start = row >> level
            var first = start + window.lowerBound
            var end = start + window.upperBound
            if carved[level].contains(first) {
                let there = carved[level]
                if end <= there.upperBound { continue }
                first = there.upperBound
                end += Self.stretch >> level
                carved[level] = max(there.lowerBound, end - Self.ring)..<end
            } else {
                carved[level] = first..<end
            }
            patches.append(
                Patch(
                    ripple: ripple, shift: UInt32(level), first: Int32(truncatingIfNeeded: first),
                    rows: UInt32(end - first)))
        }
        return patches
    }
}

/// Where the flight is: how far along the tunnel, how far the spirals have
/// turned, and what time it is, for as long as the app runs.
///
/// The three only ever grow, and a `Float` that has grown for an evening can
/// no longer tell one frame from the next. They are kept as `Double`s here,
/// and the shaders get each only as phases, wrapped at the period of whatever
/// reads it.
struct TunnelFlight {
    /// Units flown per second at normal speed.
    private static let cruise = 2.2
    /// How much faster it gets on a beat. Adding to the speed and not to the place makes it
    /// surge: the camera used to jump ahead in one frame and then slide back.
    private static let surge = 1.6
    /// How far behind the camera the wall starts, in units, at the least.
    /// Nothing back there shows (see `kTunnelVignette` in Tunnel.metal).
    static let behind = 0.025
    /// Rows of rock per unit of depth.
    nonisolated static let rowsPerUnit = 76.8
    /// The wall moves over the rock by this many rows at a time, which is one
    /// row of its coarsest level: every texel then stays on one piece of rock
    /// for as long as it is in view.
    static let step = 8.0
    /// The lattice of noise in Tunnel.metal repeats after this many cells.
    private static let lattice = 64.0
    /// Knots of the bore's breathing before it repeats, over an hour of
    /// flight.
    private static let caverns = 512.0

    /// What the shaders are told, mirrored by `TunnelFrame` in Tunnel.metal.
    struct Frame {
        /// The camera's axes, and the centerline where it sits.
        var right = SIMD3<Float>()
        var up = SIMD3<Float>()
        var forward = SIMD3<Float>()
        /// Phases of the centerline's four sines.
        var sway = SIMD4<Float>()
        /// Four knots of the bore's slow breathing, a drifting noise field…
        var cavern = SIMD4<Float>()
        var eye = SIMD2<Float>()
        /// …and where between them the camera is.
        var cavernPhase: Float = 0
        /// Depth of the wall's first row, from the camera.
        var start: Float = 0
        /// Phases of the spiral ridges, the waveform's rings and the ribs.
        var spin: Float = 0
        var ring: Float = 0
        var rib: Float = 0
        var twinkle: Float = 0
        /// Depths into the noise that glitters and the noise that steams.
        var glitter: Float = 0
        var steam: Float = 0
        /// Hues of the fog and the steam.
        var hue: Float = 0
        var steamHue: Float = 0
        /// The row of rock the wall starts at, counted from where the flight
        /// set out.
        var row: Int32 = 0
    }

    private var clock = 0.0
    private var distance = 0.0
    private var turned = 0.0
    private var underway = false

    nonisolated init() {}

    /// Speed and Twist are rates. Adding up what they come to each frame means
    /// that moving a slider changes how fast things go from here on, and not
    /// where they would have got to by now.
    mutating func advance(uniforms u: VizUniforms) {
        let seconds = underway ? Double(u.dt) : Double(u.time)
        underway = true
        clock += seconds
        distance += seconds * Double(u.speed) * Self.cruise * (1 + Self.surge * Double(u.beat))
        turned += seconds * Double(u.speed) * (0.5 + Double(u[parameter: TunnelVisualizer.Opt.twist]))
    }

    func frame(uniforms u: VizUniforms) -> Frame {
        let bend = Double(u[parameter: TunnelVisualizer.Opt.bend])
        let camera = distance
        let circle = 2 * Double.pi
        var frame = Frame()

        // The camera rides the centerline, aimed at the centerline further on
        // (that look-ahead is what keeps the mouth centered while the far end
        // swings). A slow continuous roll keeps the flight alive.
        let eye = Self.center(camera, bend: bend)
        let ahead = Self.center(camera + 2, bend: bend) - eye
        let roll = clock * 0.1 + 0.6 * sin(clock * 0.3)
        let forward = simd_normalize(SIMD3(ahead.x, ahead.y, 2))
        let right = simd_normalize(simd_cross(forward, SIMD3(sin(roll), cos(roll), 0)))
        frame.right = SIMD3<Float>(right)
        frame.up = SIMD3<Float>(simd_cross(right, forward))
        frame.forward = SIMD3<Float>(forward)
        frame.eye = SIMD2<Float>(eye)
        frame.sway = SIMD4<Float>(
            Self.wrap(camera * 0.31, circle), Self.wrap(camera * 0.17 + 4, circle),
            Self.wrap(camera * 0.23 + circle / 4, circle), Self.wrap(camera * 0.13 + 1, circle))

        let row = ((camera - Self.behind) * Self.rowsPerUnit / Self.step).rounded(.down) * Self.step
        frame.start = Float(row / Self.rowsPerUnit - camera)
        frame.row = Int32(truncatingIfNeeded: Int(row))

        let knot = (row / Self.rowsPerUnit * 0.06).rounded(.down)
        frame.cavernPhase = Float(camera * 0.06 - knot)
        for index in 0..<4 { frame.cavern[index] = cavern(at: knot + Double(index)) }

        frame.spin = Self.wrap(turned - camera * 0.4, circle)
        frame.ring = Self.wrap(camera * 0.10, 1)
        frame.rib = Self.wrap(camera * 0.9, 1)
        frame.twinkle = Self.wrap(clock * 12 + camera * 3, circle)
        frame.glitter = Self.wrap(clock * 0.6 + camera * 13, Self.lattice)
        frame.steam = Self.wrap(camera * 0.9 - clock * 0.30, Self.lattice)
        frame.hue = Self.wrap(clock * 0.01, 1)
        frame.steamHue = Self.wrap(clock * 0.008, 1)
        return frame
    }

    /// The remainder in `0..<period`, negative values included.
    private static func wrap(_ value: Double, _ period: Double) -> Float {
        let rest = value - (value / period).rounded(.down) * period
        // rounding to Float can land on the period itself
        let wrapped = Float(rest)
        return wrapped < Float(period) ? wrapped : 0
    }

    /// The same curve as `tunnelCenter` in Tunnel.metal.
    private static func center(_ z: Double, bend: Double) -> SIMD2<Double> {
        SIMD2(
            sin(z * 0.31) + 0.6 * sin(z * 0.17 + 4.0),
            cos(z * 0.23) + 0.6 * sin(z * 0.13 + 1.0)) * 0.55 * bend
    }

    /// How open the bore is at a knot, 0…1: a slice of 3D value noise that the
    /// clock drifts through, so caverns open and close.
    private func cavern(at knot: Double) -> Float {
        let z = Self.wrap(knot, Self.caverns)
        let drift = 2.9 + clock * 0.05
        let near = Self.wrap(drift.rounded(.down), Self.caverns)
        let far = Self.wrap(drift.rounded(.down) + 1, Self.caverns)
        func ease(_ x: Float) -> Float { x * x * (3 - 2 * x) }
        let across = ease(0.7)
        return simd_mix(
            simd_mix(Self.hash(1, near, z), Self.hash(2, near, z), across),
            simd_mix(Self.hash(1, far, z), Self.hash(2, far, z), across),
            ease(Self.wrap(drift, 1)))
    }

    /// A pseudo-random number in 0..<1 for a lattice point.
    private static func hash(_ x: Float, _ y: Float, _ z: Float) -> Float {
        func fract(_ v: Float) -> Float { v - v.rounded(.down) }
        var p = SIMD3<Float>(fract(x * 443.897), fract(y * 441.423), fract(z * 437.195))
        p += p.x * (p.y + 19.19) + p.y * (p.z + 19.19) + p.z * (p.x + 19.19)
        return fract((p.x + p.y) * p.z)
    }
}
