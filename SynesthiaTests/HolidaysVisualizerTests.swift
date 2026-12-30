import Foundation
import Metal
import Testing
import simd

@testable import Synesthia

/// Tests for the room of Holidays: what a canvas shows of it, when it is painted anew, and what is on the canvas in the
/// meantime.
@MainActor
@Suite(.takesTurns)
struct HolidaysVisualizerTests {

    private typealias View = HearthRoom.View

    // MARK: - What a canvas shows

    /// Where the camera sees a point of the room in the plane that a `View` is measured in, as `hearthPlace` in Hearth.h
    /// has it. What stands in front of that is farther out than it is.
    private func seen(_ point: SIMD3<Float>) -> SIMD2<Float> {
        let eye = SIMD3<Float>(0.10, 0.86, 3.20)
        let way = SIMD2(point.x - eye.x, point.y - eye.y) * eye.z / (eye.z - point.z)
        return SIMD2(eye.x, eye.y) + way
    }

    /// Whatever shape the window has, the fireplace is in it with the garland and the stockings, and nothing is
    /// stretched.
    @Test(arguments: [(480, 480), (1920, 1200), (5120, 2880), (2560, 720), (720, 2560), (480, 1080)])
    func theFireplaceIsInEveryWindow(width: Int, height: Int) throws {
        let view = View(width: width, height: height)
        #expect(abs(view.size.x / view.size.y - Float(width) / Float(height)) < 0.001)
        #expect(view.contains(HearthGas.view))
        // The stockings, as HearthRoom.metal has them: where each hangs and how large it is.
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Synesthia/Visualizers/HearthRoom.metal")
        let shader = try String(contentsOf: file, encoding: .utf8)
        let list = try #require(
            shader.firstMatch(of: /kRoomStocking_\[3\] = \{(.*?)\};/.dotMatchesNewlines()))
        let numbers = list.1.matches(of: /-?\d+\.\d+/).compactMap { Float($0.0) }
        try #require(numbers.count == 12)
        for index in 0..<3 {
            let (x, y, z, size) = (
                numbers[4 * index], numbers[4 * index + 1], numbers[4 * index + 2], numbers[4 * index + 3]
            )
            // The toes of the last one point the other way. The cuff is the widest part above them.
            let toes = (index == 2 ? -0.16 : 0.16) * size, heel = (index == 2 ? 0.07 : -0.07) * size
            for corner in [
                SIMD2(toes, 0.03), SIMD2(heel, 0.03), SIMD2(toes, -0.38 * size), SIMD2(heel, -0.38 * size),
            ] {
                let place = (seen(SIMD3(x + corner.x, y + corner.y, z + 0.03)) - view.corner) / view.size
                #expect(place.min() > 0 && place.max() < 1, "stocking \(index) at \(place)")
            }
        }
        // And it isn't a stamp in the middle of a wall either.
        #expect(view.size.y <= 1.7 || view.size.x < 2)
    }

    /// Below the size of a large window there is a pixel of the room for each of the canvas. Above it the memory would
    /// run away.
    @Test func theRoomIsPaintedAsLargeAsTheWindow() {
        for (width, height) in [(480, 480), (1920, 1200), (2880, 1800)] {
            let size = HearthRoom.size(width, height)
            #expect(size.width == width && size.height == height)
        }
        let huge = HearthRoom.size(5120, 2880)
        #expect(huge.width * huge.height <= 6_000_000 && huge.width > 3_000)
    }

    // MARK: - When it is painted anew

    private func plate(_ width: Int, _ height: Int, isDecorated: Bool = true) throws -> HearthRoom.Plate {
        let device = try #require(MetalRenderContext.shared).device
        let size = HearthRoom.size(width, height)
        return try HearthRoom.plate(
            device, size.width, size.height, isDecorated, view: View(width: width, height: height))
    }

    /// Render Scale makes the canvas smaller when the GPU has too much to do. To paint the room then would only be
    /// more.
    @Test(arguments: [(1920, 1200), (3021, 1733), (5120, 2880), (5120, 2478)])
    func renderScaleLeavesTheRoomAlone(width: Int, height: Int) throws {
        let plate = try plate(width, height)
        for scale in RenderScaleLadder.scales {
            let (w, h) = (Int(CGFloat(width) * scale), Int(CGFloat(height) * scale))
            #expect(plate.isFor(w, h, true), "\(scale)")
        }
    }

    @Test func aLargerOrAnotherWindowGetsARoomOfItsOwn() throws {
        let plate = try plate(960, 600)
        #expect(plate.isFor(960, 600, true))
        #expect(!plate.isFor(960, 600, false))
        #expect(!plate.isFor(1920, 1200, true))
        #expect(!plate.isFor(960, 500, true))
        // Four pixels of it for one of the canvas are all that a sampler looks at.
        #expect(!plate.isFor(240, 150, true))
    }

    /// Every pixel is in one of the tiles.
    @Test func theTilesCoverTheRoom() throws {
        for (width, height) in [(1, 1), (128, 128), (129, 127), (1920, 1200)] {
            let plate = try plate(width, height)
            let across = (width + HearthRoom.tile - 1) / HearthRoom.tile
            let down = HearthRoom.tiles(plate) / across
            #expect(across * HearthRoom.tile >= width && down * HearthRoom.tile >= height)
            #expect(HearthRoom.tiles(plate) == across * down)
        }
    }

    /// Painting it is spread over many frames, and each of them gets a few milliseconds of it.
    @Test(arguments: [(480, 480), (1920, 1200), (2880, 1800)])
    func noFrameHasMoreThanAPortionToPaint(width: Int, height: Int) throws {
        for isDecorated in [true, false] {
            let plate = try plate(width, height, isDecorated: isDecorated), rays = HearthRoom.rays(plate)
            var painting = HearthRoom.Painting(plate, first: rays.first, of: rays.all)
            var (frames, waited) = (0, 0)
            var had = [Int](repeating: 0, count: HearthRoom.tiles(plate))
            while !painting.isDone {
                let portion = painting.portion()
                #expect(portion.lowerBound == painting.done && !portion.isEmpty)
                let cost = painting.pieces[portion].reduce(0) { $0 + HearthRoom.cost(plate, $1) }
                #expect(cost <= HearthRoom.budget)
                // They run at once, and each adds to what is in its tile.
                #expect(Set(painting.pieces[portion].map(\.tile)).count == portion.count)
                for piece in painting.pieces[portion] {
                    // Every ray once, one after the other.
                    #expect(piece.before == had[piece.tile])
                    had[piece.tile] += piece.rays
                }
                // The picture is shown when all of it is there, and not before.
                #expect(
                    painting.canBeShown == (had.min()! >= rays.first && portion.lowerBound >= painting.first))
                if !painting.canBeShown { waited += 1 }
                painting.done = portion.upperBound
                frames += 1
            }
            #expect(had.allSatisfy { $0 == rays.all })
            // Whoever has changed the window has the small picture for no longer than this, and the best one after it.
            #expect(waited < 4 * 60 && frames < 15 * 60, "\(waited) and \(frames) frames")
        }
    }

    /// What was painted a few rays at a time is what comes of all of them at once.
    @Test func moreRaysMakeTheSamePictureBetter() throws {
        let context = try #require(MetalRenderContext.shared)
        let paint = try makeComputePipeline(
            device: context.device, library: context.library, function: "holidaysRoom")
        let (width, height) = (320, 200)
        /// The colors of all things in it, and what the fire does with them.
        func picture(first: Int, isDone: Bool) throws -> [Float] {
            var painting = HearthRoom.Painting(try plate(width, height), first: first, of: 8)
            while isDone ? !painting.isDone : !painting.canBeShown {
                try run(context) { painting.go(on: paint, $0) }
            }
            return try painting.plate.textures[0...1].flatMap { texture in
                let buffer = try read(width * height * 4, context) {
                    $0.copy(
                        from: texture, sourceSlice: 0, sourceLevel: 0,
                        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                        sourceSize: MTLSize(width: width, height: height, depth: 1), to: $1,
                        destinationOffset: 0, destinationBytesPerRow: width * 4,
                        destinationBytesPerImage: width * height * 4)
                }
                let bytes = buffer.contents().bindMemory(to: UInt8.self, capacity: buffer.length)
                return (0..<buffer.length).map { Float(bytes[$0]) / 255 }
            }
        }
        func apart(_ one: [Float], _ other: [Float]) -> Float {
            (zip(one, other).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } / Float(one.count)).squareRoot()
        }
        let whole = try picture(first: 8, isDone: true)
        let quick = apart(try picture(first: 1, isDone: false), whole)
        let better = apart(try picture(first: 1, isDone: true), whole)
        #expect(quick > 0.02 && better < 0.5 * quick, "\(quick) \(better)")
    }

    /// A room is on the canvas before it has all of its rays. It gets the others while somebody looks at it, also after
    /// the window has changed.
    @Test func theRoomOnTheCanvasGetsBetter() throws {
        let context = try #require(MetalRenderContext.shared)
        let paint = try makeComputePipeline(
            device: context.device, library: context.library, function: "holidaysRoom")
        let room = try HearthRoom(paint, device: context.device, width: 160, height: 100)
        #expect(room.shown.isFor(160, 100, true) && !room.isDone)
        for (width, height, isDecorated) in [(160, 100, true), (200, 100, true), (200, 100, false)] {
            var frames = 0
            repeat {
                try run(context) { commands in
                    room.keepUp(width: width, height: height, isDecorated: isDecorated, commands)
                }
                frames += 1
            } while !(room.isDone && room.shown.isFor(width, height, isDecorated)) && frames < 600
            #expect(frames < 200, "\(width) × \(height): \(frames) frames")
        }
    }

    // MARK: - The gas

    /// What is in a private buffer or texture.
    private func read(
        _ length: Int, _ context: MetalRenderContext,
        _ copy: (any MTLBlitCommandEncoder, any MTLBuffer) -> Void
    ) throws -> any MTLBuffer {
        let buffer = try #require(context.device.makeBuffer(length: length))
        let commands = try #require(context.queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        copy(blit, buffer)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
        return buffer
    }

    /// The numbers in a private texture, row by row from the top.
    private func pixels<Value: BitwiseCopyable>(
        _ texture: any MTLTexture, _ context: MetalRenderContext
    ) throws -> [Value] {
        let count = texture.width * texture.height, row = texture.width * MemoryLayout<Value>.stride
        let buffer = try read(row * texture.height, context) {
            $0.copy(
                from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                sourceSize: MTLSize(width: texture.width, height: texture.height, depth: 1), to: $1,
                destinationOffset: 0, destinationBytesPerRow: row,
                destinationBytesPerImage: row * texture.height)
        }
        let values = buffer.contents().bindMemory(to: Value.self, capacity: count)
        return (0..<count).map { values[$0] }
    }

    private func gas() throws -> (gas: HearthGas, context: MetalRenderContext) {
        let context = try #require(MetalRenderContext.shared)
        let pipelines = try HearthGas.Pipelines(device: context.device, library: context.library)
        return (try HearthGas(pipelines, device: context.device), context)
    }

    private func run(_ context: MetalRenderContext, _ work: (any MTLCommandBuffer) -> Void) throws {
        let commands = try #require(context.queue.makeCommandBuffer())
        work(commands)
        commands.commit()
        commands.waitUntilCompleted()
        try #require(commands.status == .completed)
    }

    /// Above the opening there is stone. A spark goes up the chimney or comes out below the arch.
    @Test func noSparkFliesThroughTheChimneyBreast() throws {
        let (gas, context) = try gas()
        /// As `hearthOpening` in Hearth.h, below zero in the opening.
        func opening(_ p: SIMD4<Float>) -> Float {
            max(abs(p.x) - 0.56, simd_length(SIMD2(p.x, p.y + 0.145)) - 0.985)
        }
        var (through, out) = (0, 0)
        var before = [SIMD4<Float>](repeating: SIMD4(repeating: 0), count: HearthFire.sparkCount)
        for frame in 0..<240 {
            // All that a log which breaks throws, and more.
            var step = HearthFire.warm(from: frame, count: 1)[0]
            (step.firstSpark, step.sparks) = (Float(frame * 9 % HearthFire.sparkCount), 9)
            (step.throwing, step.isBreak, step.supply) = (1, 1, 1.1)
            try run(context) { gas.go([step], $0) }
            let stride = 2 * MemoryLayout<SIMD4<Float>>.stride
            let buffer = try read(HearthFire.sparkCount * stride, context) {
                $0.copy(from: gas.sparks, sourceOffset: 0, to: $1, destinationOffset: 0, size: $1.length)
            }
            let all = buffer.contents().bindMemory(to: SIMD4<Float>.self, capacity: 2 * HearthFire.sparkCount)
            for spark in 0..<HearthFire.sparkCount {
                let now = all[2 * spark], old = before[spark]
                before[spark] = now
                guard now.w > 0 else { continue }
                // The front is 9 cm thick. Nothing gets a centimeter into it.
                if now.z > -0.08, now.z < 0, opening(now) > 0.01 { through += 1 }
                // The same spark, a sixtieth of a second later, on the other side of it.
                guard old.w > now.w, old.z < 0, now.z >= 0 else { continue }
                let place = simd_mix(old, now, SIMD4(repeating: old.z / (old.z - now.z)))
                if opening(place) < 0.01 { out += 1 } else { through += 1 }
            }
        }
        #expect(through == 0)
        #expect(out > 0)
    }

    /// A band has its place in the fire: what it feeds burns there, and the light comes from there.
    @Test func itBurnsWhereItIsFed() throws {
        func lamps(_ fed: Range<Int>) throws -> SIMD4<Float> {
            let (gas, context) = try gas()
            for frame in 0..<90 {
                var step = HearthFire.warm(from: frame, count: 1)[0]
                for index in 0..<16 { step.feed[index] = fed.contains(index) ? 1.6 : 0.4 }
                try run(context) {
                    gas.go([step], $0); gas.light(1.0 / 60, $0)
                }
            }
            let buffer = try read(16, context) {
                $0.copy(from: gas.lamps, sourceOffset: 0, to: $1, destinationOffset: 0, size: 16)
            }
            return buffer.contents().load(as: SIMD4<Float>.self)
        }
        let (left, right) = (try lamps(0..<3), try lamps(13..<16))
        #expect(left.x / left.z > 1.3 * right.x / right.z, "\(left) \(right)")
    }

    /// What the canvas shows, if it shows the fireplace and nothing else, with the logs there.
    private func frame(_ logs: [8 of SIMD4<Float>]) -> HolidaysVisualizer.Frame {
        HolidaysVisualizer.Frame(
            canvas: HearthGas.view, plate: HearthGas.view, logs: logs,
            wires: [4 of SIMD4<Float>](repeating: SIMD4(repeating: 0)), candles: SIMD4(repeating: 0),
            wave: SIMD2(repeating: 0), glow: 1, swell: 0, time: 0, pixel: 0.001)
    }

    /// How deep the wood is gets remembered from frame to frame. A log that breaks is somewhere else in the next one.
    @Test func aLogThatHasMovedIsSeenWhereItIs() throws {
        let (gas, context) = try gas(), (other, _) = try self.gas()
        let logs = HearthFire().look.logs
        var moved = logs
        for end in 4..<8 { moved[end].y += 0.05 }
        func look(_ gas: HearthGas, _ logs: [8 of SIMD4<Float>]) throws -> [Float] {
            try run(context) { gas.look(frame(logs), VizUniforms(), hasBurned: true, $0) }
            return try pixels(gas.wood, context)
        }
        let before = try look(gas, logs), after = try look(gas, moved), wanted = try look(other, moved)
        #expect(after == wanted && after != before)
        // The coals stay where they are: in the lower quarter of this picture, and not at its sides.
        let coals: [Float16] = try pixels(gas.bed, context), width = gas.bed.width
        let seen = coals.indices.filter { coals[$0] < 1 }
        #expect(seen.count > coals.count / 20)
        #expect(seen.allSatisfy { $0 / width > gas.bed.height * 3 / 4 && 40..<(width - 40) ~= $0 % width })
    }

    /// When the flames leap, the places where they were stay about as bright for a moment. A flame that stands still
    /// is as bright as it is.
    @Test func aPlaceInTheFireIsExposedForAMoment() throws {
        let (gas, context) = try gas()
        let frame = frame(HearthFire().look.logs)
        var uniforms = VizUniforms()
        uniforms.dt = 1.0 / 60
        /// How far the average cell of the coarse grid is from being left alone, after another picture.
        func change(_ steps: [HearthFire.Step]) throws -> Float {
            try run(context) {
                gas.go(steps, $0); gas.look(frame, uniforms, hasBurned: !steps.isEmpty, $0)
            }
            let (width, height) = (gas.even.width, gas.even.height)
            let buffer = try read(256 * height, context) {
                $0.copy(
                    from: gas.even, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                    sourceSize: MTLSize(width: width, height: height, depth: 1), to: $1, destinationOffset: 0,
                    destinationBytesPerRow: 256, destinationBytesPerImage: 256 * height)
            }
            var sum: Float = 0
            for row in 0..<height {
                let cells = (buffer.contents() + 256 * row).bindMemory(to: Float16.self, capacity: width)
                sum += (0..<width).reduce(0) { $0 + abs(Float(cells[$1]) - 1) }
            }
            return sum / Float(width * height)
        }
        // The first picture has nothing before it.
        #expect(try change([]) < 0.01)
        let leap = try change(HearthFire.warm(from: 0, count: 20))
        #expect(leap > 0.05)
        var after: Float = 0
        for _ in 0..<40 { after = try change([]) }
        #expect(after < 0.1 * leap)
    }

    /// A ray leaves out every block of the gas that it is told is empty. So a flame of a single cell has to be found,
    /// also in the corner of a block, where the rays of the next one see it as well.
    @Test func noFlameIsInABlockThatIsCalledEmpty() throws {
        let context = try #require(MetalRenderContext.shared)
        let find = try makeComputePipeline(
            device: context.device, library: context.library, function: "holidaysBlocks")
        let (cells, side) = (MTLSize(width: 32, height: 24, depth: 16), 8)
        func texture(_ format: MTLPixelFormat, _ size: MTLSize) throws -> any MTLTexture {
            let descriptor = MTLTextureDescriptor()
            (descriptor.textureType, descriptor.pixelFormat) = (.type3D, format)
            (descriptor.width, descriptor.height, descriptor.depth) = (size.width, size.height, size.depth)
            (descriptor.usage, descriptor.storageMode) = ([.shaderRead, .shaderWrite], .shared)
            return try #require(context.device.makeTexture(descriptor: descriptor))
        }
        let heat = try texture(.rg16Float, cells)
        let count = MTLSize(width: 4, height: 3, depth: 2)
        let blocks = try texture(.r8Unorm, count)
        /// Which blocks have something in them, if only one cell burns.
        func found(_ x: Int, _ y: Int, _ z: Int) throws -> Set<SIMD3<Int>> {
            var values = [Float16](repeating: 0, count: 2 * cells.width * cells.height * cells.depth)
            values[2 * (x + cells.width * (y + cells.height * z)) + 1] = 0.5
            heat.replace(
                region: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: cells), mipmapLevel: 0, slice: 0,
                withBytes: values, bytesPerRow: 4 * cells.width,
                bytesPerImage: 4 * cells.width * cells.height)
            try run(context) { commands in
                let encoder = commands.makeComputeCommandEncoder()!
                encoder.setTextures([heat, blocks], range: 0..<2)
                encoder.setComputePipelineState(find)
                encoder.dispatchThreads(
                    count, threadsPerThreadgroup: MTLSize(width: 4, height: 3, depth: 2))
                encoder.endEncoding()
            }
            var bytes = [UInt8](repeating: 0, count: count.width * count.height * count.depth)
            blocks.getBytes(
                &bytes, bytesPerRow: count.width, bytesPerImage: count.width * count.height,
                from: MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: count), mipmapLevel: 0, slice: 0)
            return Set(
                bytes.indices.filter { bytes[$0] > 0 }.map {
                    SIMD3($0 % 4, $0 / 4 % 3, $0 / 12)
                })
        }
        for x in 8..<16 {
            for y in [8, 11, 15] {
                for z in [0, 5, 7, 8, 15] {
                    let blocks = try found(x, y, z)
                    #expect(blocks.contains(SIMD3(x / side, y / side, z / side)), "\(x) \(y) \(z)")
                    #expect(blocks.count <= 2)
                }
            }
        }
        // The first cell of the block behind is one that a ray through this one still sees.
        #expect(try found(12, 12, 8) == [SIMD3(1, 1, 0), SIMD3(1, 1, 1)])
    }

    // MARK: - On the canvas

    /// A canvas with a fire on it.
    private final class Stage {
        let context: MetalRenderContext
        private let visualizer: any Visualizer
        private let music: MusicTextures
        private var composer = FrameComposer()
        private var frame = 0
        var tuning = VisualizerTuning.defaults(for: HolidaysVisualizer.descriptor)
        var size: (width: Int, height: Int)
        /// What is to be heard. The Count only goes on if there is one.
        var moment = SongMoment()
        var (bass, treble): (Float, Float) = (0.6, 0.4)
        /// The bands from 0 to 1, by where they are among them.
        var bands: (Float) -> Float = { _ in 0.5 }
        /// The colors of the last frame, row by row, from 0 to 1.
        private(set) var colors: [SIMD3<Float>] = []

        init(_ width: Int, _ height: Int) async throws {
            size = (width, height)
            context = try #require(MetalRenderContext.shared)
            let workshop = VisualizerWorkshop(
                device: context.device, library: context.library, pixelFormat: .bgra8Unorm)
            visualizer = try #require(
                await workshop.build(HolidaysVisualizer.descriptor.make, width: width, height: height))
            music = try MusicTextures(device: context.device)
        }

        /// So many frames, and how bright each pixel of the last one is, row by row, from 0 to 1.
        func play(_ frames: Int) throws -> [Float] {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: size.width, height: size.height, mipmapped: false)
            (descriptor.usage, descriptor.storageMode) = (.renderTarget, .shared)
            let canvas = try #require(context.device.makeTexture(descriptor: descriptor))
            var snapshot = AudioSnapshot()
            snapshot.bands = snapshot.bands.indices.map { bands(Float($0) / Float(snapshot.bands.count - 1)) }
            (snapshot.bass, snapshot.mid, snapshot.treble, snapshot.level) = (bass, 0.5, treble, 0.5)
            for _ in 0..<frames {
                frame += 1
                if moment.hasGrid { goOn() }
                composer.advance(
                    snapshot: snapshot, moment: moment, time: Float(frame) / 60, dt: 1 / 60,
                    reduceMotion: false, music: music)
                let uniforms = composer.uniforms(
                    tuning: tuning, descriptor: HolidaysVisualizer.descriptor,
                    resolution: SIMD2(Float(size.width), Float(size.height)), sinceBuild: 10)
                let commands = try #require(context.queue.makeCommandBuffer())
                visualizer.draw(
                    VisualizerFrame(
                        target: FrameTarget(canvas), commandBuffer: commands, uniforms: uniforms,
                        snapshot: snapshot, music: music))
                commands.commit()
                commands.waitUntilCompleted()
                try #require(commands.status == .completed)
            }
            var bytes = [UInt8](repeating: 0, count: size.width * size.height * 4)
            canvas.getBytes(
                &bytes, bytesPerRow: size.width * 4,
                from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
            colors = (0..<size.width * size.height).map { pixel in
                SIMD3(Float(bytes[4 * pixel + 2]), Float(bytes[4 * pixel + 1]), Float(bytes[4 * pixel])) / 255
            }
            return colors.map { simd_dot($0, SIMD3(0.2126, 0.7152, 0.0722)) }
        }

        /// A song with 120 beats a minute, in its first Section.
        func beginSong() {
            (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
            (moment.energy, moment.drum) = (0.7, 0.8)
        }

        private func goOn() {
            let before = moment.beats.rounded(.down)
            moment.beats += 1 / 30
            let beat = (moment.beats + 1e-6).rounded(.down)
            (moment.beatInBar, moment.bar) = (Int(beat) % 4, Int(beat) / 4)
            moment.sincePulse += 1 / 60
            moment.sinceDrop += 1 / 30
            if beat > before { (moment.pulses, moment.sincePulse) = (moment.pulses + 1, 0) }
        }
    }

    /// The pixels where the garland is, from its left end to its right one.
    private func garland(_ size: (width: Int, height: Int)) -> [Int] {
        (0..<size.height).filter { 0.06...0.27 ~= Double($0) / Double(size.height) }.flatMap { row in
            (0..<size.width).filter { 0.12...0.86 ~= Double($0) / Double(size.width) }.map {
                row * size.width + $0
            }
        }
    }

    /// How far apart two pictures are in a part of them, in the pixel in which they are farthest apart.
    private func change(
        _ one: [Float], _ other: [Float], _ size: (width: Int, height: Int), x: ClosedRange<Double>,
        y: ClosedRange<Double>
    ) -> Float {
        var most: Float = 0
        for row in 0..<size.height where y.contains(Double(row) / Double(size.height)) {
            for column in 0..<size.width where x.contains(Double(column) / Double(size.width)) {
                most = max(most, abs(one[row * size.width + column] - other[row * size.width + column]))
            }
        }
        return most
    }

    /// The average of a part of a picture, from 0 to 1 each way and from the top.
    private func light(
        _ picture: [Float], _ size: (width: Int, height: Int), x: ClosedRange<Double>, y: ClosedRange<Double>
    ) -> Float {
        var (sum, count) = (Float(0), Float(0))
        for row in 0..<size.height where y.contains(Double(row) / Double(size.height)) {
            for column in 0..<size.width where x.contains(Double(column) / Double(size.width)) {
                sum += picture[row * size.width + column]
                count += 1
            }
        }
        return sum / max(count, 1)
    }

    /// Nobody sees it being lit: it burns in the first frame, in the middle, and the room around it is dark.
    @Test func itBurnsInTheFirstFrame() async throws {
        let stage = try await Stage(160, 100)
        let first = try stage.play(1)
        let fire = light(first, stage.size, x: 0.42...0.58, y: 0.5...0.66)
        #expect(fire > 0.3)
        #expect(light(first, stage.size, x: 0.02...0.12, y: 0.55...0.95) < 0.25 * fire)
        let second = try stage.play(60)
        let (before, after) = (first.reduce(0, +), second.reduce(0, +))
        #expect(abs(after - before) < 0.4 * before)
    }

    /// While somebody drags the window the old room is on the canvas, and soon after that a new one.
    @Test func aResizedWindowGetsItsRoom() async throws {
        let stage = try await Stage(160, 100)
        _ = try stage.play(5)
        for width in stride(from: 164, through: 200, by: 4) {
            stage.size = (width, 100)
            let picture = try stage.play(1)
            #expect(light(picture, stage.size, x: 0.42...0.58, y: 0.5...0.66) > 0.2)
        }
        // More of the room than there was: the small picture has it in the same frame.
        stage.size = (320, 100)
        let wide = try stage.play(1)
        // Then in full: the same picture as that of a canvas that has always had this size.
        let other = try await Stage(320, 100)
        let (now, always) = (try stage.play(100), try other.play(116))
        let corner = zip(now, always).enumerated().filter { $0.offset % 320 < 80 && $0.offset / 320 > 60 }
        #expect(corner.allSatisfy { abs($0.element.0 - $0.element.1) < 0.04 })
        /// A window, and next to it a wall that is nearly black.
        let new = always.indices.filter { $0 % 320 < 64 && $0 / 320 < 45 }
        let apart = new.reduce(0) { $0 + abs(wide[$1] - always[$1]) } / Float(new.count)
        #expect(apart < 0.03, "\(apart)")
    }

    /// On every beat other bulbs light up, and what is around them with them.
    @Test func everyBeatLightsOtherBulbs() async throws {
        let stage = try await Stage(640, 400)
        stage.beginSong()
        let garland = garland(stage.size)
        // Into the second bar, and to a tenth of a second after its second beat. On the first one the light runs.
        _ = try stage.play(5 * 30 + 5)
        let pictures = try (0..<3).map { _ in
            let picture = try stage.play(1)
            _ = try stage.play(29)
            return picture
        }
        // The candles are bright all the time.
        let changing = garland.filter { pixel in pictures.contains { $0[pixel] < 0.6 } }
        let lit = pictures.map { picture in Set(changing.filter { picture[$0] > 0.6 }) }
        for (one, other) in zip(lit, lit.dropFirst()) {
            #expect(one.count > 15 && other.count > 15, "\(one.count) \(other.count)")
            #expect(one.intersection(other).count * 4 < min(one.count, other.count))
        }
    }

    /// The white cuff of a stocking hangs right under the garland, and there is no bulb in front of it.
    @Test func theChainLightsWhatIsNextToIt() async throws {
        func cuff(palette: Int) async throws -> SIMD3<Float> {
            let stage = try await Stage(640, 400)
            stage.tuning.paletteIndex = palette
            stage.beginSong()
            var sum = SIMD3<Float>.zero
            _ = try stage.play(4 * 30 + 10)
            for _ in 0..<4 {
                _ = try stage.play(30)
                for row in 97..<111 { for x in 487..<521 { sum += stage.colors[row * 640 + x] } }
            }
            return sum / Float(4 * 14 * 34)
        }
        let (prism, ember) = (try await cuff(palette: 0), try await cuff(palette: 1))
        // The glow of the bulbs lies over the cuff as well. That alone makes 0.02.
        #expect(prism.z > ember.z + 0.08, "\(prism) \(ember)")
    }

    /// On the first beat of a bar a light runs along the garland from the middle to both ends.
    @Test func theLightRunsAlongTheGarland() async throws {
        let stage = try await Stage(640, 400)
        stage.beginSong()
        _ = try stage.play(4 * 30)
        /// How bright the garland is at two places, on both sides of the middle: 0.3 m from there and 0.75 m.
        func light(_ picture: [Float]) -> (near: Float, far: Float) {
            func part(_ x: Double) -> Float {
                let places = [0.5 - x / 2.72, 0.5 + x / 2.72]
                let pixels = garland(stage.size).filter { pixel in
                    places.contains { abs(Double(pixel % 640) / 640 - $0) < 0.035 }
                }
                return pixels.reduce(0) { $0 + picture[$1] } / Float(pixels.count)
            }
            return (part(0.3), part(0.75))
        }
        let early = light(try stage.play(6)), late = light(try stage.play(10))
        #expect(early.near / early.far > 1.6 * late.near / late.far, "\(early) \(late)")
    }

    /// The bass is in the coals: without it they are dark between the flames, and the slab in front of them is darker.
    @Test func theCoalsGlowWithTheBass() async throws {
        func coals(_ bass: Float) async throws -> (lumps: Float, slab: Float) {
            let stage = try await Stage(640, 400)
            // A small fire, so that nothing else lights them.
            stage.tuning.options["flameHeight"] = 0.4
            stage.bass = bass
            let picture = try stage.play(90)
            return (
                light(picture, stage.size, x: 0.42...0.58, y: 0.755...0.78),
                light(picture, stage.size, x: 0.44...0.56, y: 0.80...0.83)
            )
        }
        let (without, with) = (try await coals(0), try await coals(1))
        #expect(with.lumps > 1.8 * without.lumps, "\(without) \(with)")
        #expect(with.slab > 1.15 * without.slab)
    }

    /// The treble twinkles in the bulbs, each place with a band of its own, and the candles burn higher with it.
    @Test func theBulbsAndTheCandlesHaveTheTreble() async throws {
        let stages = [try await Stage(640, 400), try await Stage(640, 400), try await Stage(640, 400)]
        for (stage, treble) in zip(stages, [Float(0), 0, 1]) { stage.treble = treble }
        stages[0].bands = { _ in 0 }
        stages[1].bands = { $0 > 0.6 ? 1 : 0 }
        stages[2].bands = { _ in 0 }
        let pictures = try stages.map { try $0.play(90) }
        let size = stages[0].size
        let bulbs = garland(size).filter { pictures[0][$0] > 0.35 || pictures[1][$0] > 0.35 }
        let twinkle = pictures.map { picture in bulbs.reduce(0) { $0 + picture[$1] } / Float(bulbs.count) }
        #expect(twinkle[1] > 1.2 * twinkle[0], "\(twinkle)")
        // The wall behind the first candle, which the bands leave alone.
        let wall = pictures.map { light($0, size, x: 0.19...0.23, y: 0.02...0.055) }
        #expect(wall[2] > 1.4 * wall[0] && abs(wall[1] - wall[0]) < 0.1 * wall[0], "\(wall)")
    }

    /// Each color by the strongest of the three in the flames. The two-toned one has both of its colors.
    @Test func everyFlameColorIsWhatItIsCalled() async throws {
        func flames(_ color: Int, palette: Int = 0) async throws -> (all: SIMD3<Float>, red: Int, green: Int)
        {
            let stage = try await Stage(320, 200)
            stage.tuning.options["flameColor"] = Double(color)
            stage.tuning.paletteIndex = palette
            _ = try stage.play(60)
            var pixels: [SIMD3<Float>] = []
            for row in 76...120 {
                pixels += stage.colors[(row * 320 + 134)...(row * 320 + 186)].filter { $0.max() > 0.35 }
            }
            try #require(pixels.count > 200)
            let sum = pixels.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1 }
            let red = pixels.count { $0.x > 1.5 * $0.y }, green = pixels.count { $0.y > 1.5 * $0.x }
            return (sum / Float(pixels.count), red, green)
        }
        let natural = try await flames(0)
        #expect(natural.all.x > natural.all.y && natural.all.y > 2 * natural.all.z, "\(natural)")
        let two = try await flames(1)
        #expect(two.red > 40 && two.green > 40, "\(two)")
        let blue = try await flames(2)
        #expect(blue.all.z > 1.15 * blue.all.x, "\(blue)")
        let green = try await flames(3)
        #expect(green.all.y > 1.3 * green.all.x && green.all.y > 1.3 * green.all.z, "\(green)")
        let violet = try await flames(4)
        #expect(violet.all.z > 1.15 * violet.all.y && violet.all.x > violet.all.y, "\(violet)")
        // Mono, and another one.
        let mono = try #require(Palettes.names.firstIndex(of: "Mono"))
        let gray = try await flames(5, palette: mono).all, other = try await flames(5, palette: 1).all
        #expect(gray.max() < 1.25 * gray.min(), "\(gray)")
        #expect(other.max() > 1.35 * other.min(), "\(other)")
    }

    /// On a Drop the gas has to go around the logs where the picture has them.
    @Test func theGasBurnsWhereTheLogsAreSeen() {
        var (fire, composer) = (HearthFire(), FrameComposer())
        var moment = SongMoment()
        (moment.hasGrid, moment.confidence, moment.strength, moment.pulseStrength) = (true, 1, 1, 1)
        var moved = 0
        for frame in 0..<120 {
            moment.beats += 1 / 30
            moment.sinceDrop = frame < 30 ? SongMoment.farAway : Double(frame - 30) / 30
            composer.advance(
                snapshot: AudioSnapshot(), moment: moment, time: 0, dt: 1 / 60, reduceMotion: false,
                music: nil)
            let u = composer.uniforms(
                tuning: .defaults(for: HolidaysVisualizer.descriptor),
                descriptor: HolidaysVisualizer.descriptor,
                resolution: SIMD2(1920, 1200), sinceBuild: 10)
            let before = fire.look.logs[4]
            for step in fire.go(u, AudioSnapshot(), sparks: 1, height: 1) {
                #expect((0..<8).allSatisfy { step.logs[$0] == fire.look.logs[$0] })
            }
            if fire.look.logs[4] != before { moved += 1 }
        }
        #expect(moved > 10)
    }

    /// Whoever has switched them off never sees them, and whoever does it now has a room without them within a second.
    @Test func theDecorationsCanGo() async throws {
        let (stage, without) = (try await Stage(160, 100), try await Stage(160, 100))
        without.tuning.options["decorations"] = 0
        let with = try stage.play(30), first = try without.play(1)
        stage.tuning.options["decorations"] = 0
        let later = try stage.play(60)
        // The tree is at the right, and the gifts are below it. Then there is only a dark wall, but the fire still
        // burns.
        let gifts = light(with, stage.size, x: 0.86...1, y: 0.75...0.95)
        for picture in [first, later] {
            #expect(light(picture, stage.size, x: 0.86...1, y: 0.75...0.95) < 0.8 * gifts)
            #expect(light(picture, stage.size, x: 0.42...0.58, y: 0.5...0.66) > 0.3)
        }
        #expect(change(with, later, stage.size, x: 0.9...1, y: 0.0...0.7) > 0.2)
    }

    /// Three of the four candles burn in the first Section, and the second one from the left doesn't.
    @Test func theCandlesOfASectionBurn() async throws {
        let stage = try await Stage(640, 400)
        let picture = try stage.play(60)
        let view = View(width: 640, height: 400)
        // The wicks, as in Hearth.h, and a flame is about 3 cm high.
        let wicks: [SIMD3<Float>] = [
            [-0.665, 1.262, 0.085], [-0.560, 1.222, 0.125], [-0.475, 1.180, 0.075], [0.500, 1.240, 0.090],
        ]
        let flames = wicks.map { wick in
            let place = (seen(wick + SIMD3(0, 0.012, 0)) - view.corner) / view.size
            let (column, row) = (Int(place.x * 640), Int((1 - place.y) * 400))
            return (-2...2).flatMap { y in (-1...1).map { picture[(row + y) * 640 + column + $0] } }.max()!
        }
        for lit in [0, 2, 3] { #expect(flames[lit] > flames[1] + 0.15, "\(flames)") }
    }

    /// Both ends of each Option, and where in the picture that shows. The rest of it stays as it is, so none of them can
    /// have the slot of another.
    @Test func everyOptionDoesWhatItSays() async throws {
        func picture(_ option: String, _ value: Double) async throws -> [Float] {
            let stage = try await Stage(320, 200)
            stage.tuning.options[option] = value
            return try stage.play(50)
        }
        let size = (width: 320, height: 200)
        let fire = (x: 0.32...0.68, y: 0.35...0.75)
        let window = (x: 0.0...0.12, y: 0.0...0.44)

        let (low, high) = (try await picture("flameHeight", 0.4), try await picture("flameHeight", 1.6))
        let above = 0.36...0.50
        #expect(
            light(high, size, x: 0.42...0.58, y: above) > 1.5 * light(low, size, x: 0.42...0.58, y: above))
        #expect(change(low, high, size, x: window.x, y: window.y) < 0.1)

        let (none, many) = (try await picture("sparks", 0), try await picture("sparks", 2))
        #expect(change(none, many, size, x: fire.x, y: fire.y) > 0.1)
        let flames = (light(none, size, x: fire.x, y: fire.y), light(many, size, x: fire.x, y: fire.y))
        #expect(abs(flames.0 - flames.1) < 0.02)

        let (clear, snowy) = (try await picture("snow", 0), try await picture("snow", 1.6))
        #expect(change(clear, snowy, size, x: window.x, y: window.y) > 0.1)
        #expect(change(clear, snowy, size, x: fire.x, y: fire.y) < 0.05)

        let (natural, violet) = (try await picture("flameColor", 0), try await picture("flameColor", 4))
        #expect(change(natural, violet, size, x: fire.x, y: fire.y) > 0.1)
        #expect(change(natural, violet, size, x: window.x, y: window.y) < 0.05)
    }
}
