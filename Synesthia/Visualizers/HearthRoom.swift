import Foundation
import Metal
import simd

/// The room of Holidays, painted once for a size of the canvas.
///
/// Rays look at every pixel of it, and what they find isn't how the room looks but what it does with each of its
/// lights: the left, the middle and the right of the fire, the candles, the four wires of the chain and the window.
/// The visualizer turns those up and down, so shadows and highlights move for next to nothing.
///
/// All of it is more than a second of work for the GPU. So `prepare` paints it with one to four rays for each pixel, off
/// the main thread, and the frames after that add the others to what is there, a few milliseconds at a time. Nobody
/// waits for that, and edges get smoother while one looks. Another size of the window is painted the same way. In the meantime
/// there is a small picture of much more of the room than any window shows.
final class HearthRoom {
    /// The rectangle of the front of the fireplace that a canvas shows, in meters. Mirrored by `HearthView` in
    /// Hearth.h.
    nonisolated struct View: Equatable {
        var corner: SIMD2<Float>
        var size: SIMD2<Float>

        /// How much of the room is as high as the picture.
        static let tall: Float = 1.70
        /// What must not be cut off: the fireplace with the stockings beside it. They hang in front of it, so the
        /// camera sees them farther out than they are.
        static let least: Float = 1.92
        static let bottom: Float = -0.28

        init(corner: SIMD2<Float>, size: SIMD2<Float>) { (self.corner, self.size) = (corner, size) }

        init(width: Int, height: Int) {
            let aspect = Float(max(width, 1)) / Float(max(height, 1))
            let tall = max(Self.tall, Self.least / aspect)
            // What an upright window has too much of goes to the floor and to the wall above.
            size = SIMD2(tall * aspect, tall)
            corner = SIMD2(-size.x / 2, Self.bottom - 0.4 * (tall - Self.tall))
        }

        func contains(_ other: View) -> Bool {
            let (far, otherFar) = (corner + size, other.corner + other.size)
            return all(corner .<= other.corner + 0.004) && all(far .>= otherFar - 0.004)
        }
    }

    /// What to paint next. Mirrored by `RoomOrder` in HearthRoom.metal.
    nonisolated struct Order: Equatable {
        var view: View
        var canvas: SIMD2<Float>
        var corner = SIMD2<UInt32>(0, 0)
        var decorations: Float
        /// How many rays each pixel has had already, and how many it gets now.
        var before: Float
        var rays: Float
    }

    /// What was painted, and for whom.
    nonisolated struct Plate: @unchecked Sendable {
        let width: Int
        let height: Int
        let isDecorated: Bool
        let view: View
        let textures: [any MTLTexture]

        /// Whether a canvas can show it for good. A smaller canvas can, as long as four pixels of the plate make one
        /// of its own. Otherwise Render Scale would have the room painted whenever the GPU has too much to do.
        func isFor(_ width: Int, _ height: Int, _ isDecorated: Bool) -> Bool {
            let (view, plate) = (View(width: width, height: height), HearthRoom.size(width, height))
            // Where the room is smaller than the canvas, another Render Scale can round it to a pixel or two more.
            let least = plate.width < width ? plate.width - 2 : plate.width
            return self.isDecorated == isDecorated && self.view.contains(view) && view.contains(self.view)
                && self.width >= least && self.width <= max(plate.width, 2 * width + 2)
        }
    }

    /// Some rays for each pixel of a tile.
    nonisolated struct Piece: Equatable {
        var tile: Int
        /// How many there have been before, and how many come now.
        var before: Int
        var rays: Int
    }

    /// A plate and what there is still to paint of it: every tile once, and then more rays for each.
    nonisolated struct Painting: @unchecked Sendable {
        let plate: Plate
        let pieces: [Piece]
        /// How many of them make a picture that can be shown.
        let first: Int
        var done = 0

        var canBeShown: Bool { done >= first }
        var isDone: Bool { done == pieces.count }

        init(_ plate: Plate, first few: Int, of rays: Int) {
            self.plate = plate
            let tiles = 0..<HearthRoom.tiles(plate)
            let costs = tiles.map { HearthRoom.cost(plate, $0).ray }
            /// Needles take so long that a frame only has time for two rays at once. Then all other tiles have their turn
            /// before the next two, because no tile can be painted twice in one frame.
            func pieces(_ rays: Range<Int>) -> [Piece] {
                tiles.flatMap { tile in
                    let most = costs[tile] > 0.1 ? 2 : max(rays.count, 1)
                    return stride(from: rays.lowerBound, to: rays.upperBound, by: most).map {
                        Piece(tile: tile, before: $0, rays: min(most, rays.upperBound - $0))
                    }
                }
            }
            let picture = pieces(0..<few).sorted { ($0.before, $0.tile) < ($1.before, $1.tile) }
            first = picture.count
            // They also need the other rays most, so theirs come first.
            let others = pieces(few..<rays).sorted {
                (-costs[$0.tile], $0.before, $0.tile) < (-costs[$1.tile], $1.before, $1.tile)
            }
            self.pieces = picture + others
        }

        /// The next pieces that one frame has time for, at least one.
        func portion() -> Range<Int> {
            guard !isDone else { return done..<done }
            var (end, sum) = (done + 1, HearthRoom.cost(plate, pieces[done]))
            // They all run at once, and each adds to what is there, so no two may be about the same tile.
            var tiles: Set<Int> = [pieces[done].tile]
            // The picture has to be whole before anything gets better.
            let limit = canBeShown ? pieces.count : first
            while end < limit {
                sum += HearthRoom.cost(plate, pieces[end])
                if sum > HearthRoom.budget || !tiles.insert(pieces[end].tile).inserted { break }
                end += 1
            }
            return done..<end
        }

        mutating func go(on pipeline: any MTLComputePipelineState, _ commands: any MTLCommandBuffer) {
            let portion = portion()
            HearthRoom.paint(plate, pieces[portion], pipeline, commands)
            done = portion.upperBound
        }
    }

    nonisolated static let formats: [MTLPixelFormat] = [
        .rgba8Unorm, .rgba8Unorm, .rgba8Unorm, .rgba8Unorm, .rgba16Float,
    ]
    /// A side of a tile, in pixels.
    nonisolated static let tile = 64
    /// For how many frames a size has to stand still before it is painted. Somebody who drags a window has another one
    /// in every frame.
    private static let patience = 12
    /// A room that is on the canvas already gets more rays in every so many frames. Nobody waits for them, and the others
    /// have the GPU for themselves.
    private static let pause = 3

    private nonisolated let device: any MTLDevice
    private nonisolated let paint: any MTLComputePipelineState
    private nonisolated(unsafe) var painting: Painting
    /// The small picture, for a window that suddenly shows more of the room than was painted.
    private nonisolated(unsafe) var spare: Painting
    /// Such a one without decorations, for the first frame of somebody who has switched them off. `prepare` can't ask for
    /// an Option. After that frame it is only 5 MB that nobody needs.
    private nonisolated(unsafe) var bare: Painting?
    /// The one that is being painted for another size, or for other decorations.
    private var next: Painting?
    /// What the last frame asked for, and for how many frames now.
    private var asked: (width: Int, height: Int, isDecorated: Bool, frames: Int) = (0, 0, true, 0)
    private var paused = 0

    /// What is on the canvas.
    var shown: Plate { painting.plate }
    /// Whether that has all of its rays.
    var isDone: Bool { painting.isDone && next == nil }

    nonisolated init(
        _ paint: any MTLComputePipelineState, device: any MTLDevice, width: Int, height: Int
    ) throws {
        (self.device, self.paint) = (device, paint)
        let view = View(width: width, height: height)
        painting = try Self.painting(device, width, height, true)
        spare = try Self.small(device, true, around: view)
        bare = try Self.small(device, false, around: view)
        guard let queue = device.makeCommandQueue() else {
            throw VisualizerError.allocationFailed("A queue for the hearth")
        }
        // In many small pieces, because another visualizer is on the canvas and wants the GPU as well.
        func paintAll(_ painting: inout Painting) throws {
            while !painting.canBeShown {
                guard let commands = queue.makeCommandBuffer() else {
                    throw VisualizerError.allocationFailed("Hearth room, a command buffer")
                }
                painting.go(on: paint, commands)
                commands.commit()
                commands.waitUntilCompleted()
                // Without this a GPU that has just given up would leave a hole in the wall for good.
                guard commands.status == .completed else {
                    throw VisualizerError.allocationFailed("Hearth room, a part of the picture")
                }
            }
        }
        try paintAll(&painting)
        try paintAll(&spare)
        if var some = bare { try paintAll(&some); bare = some }
    }

    /// Goes on with a room of this size, if the one that is shown has another, or makes that one better. Once per frame,
    /// before it is drawn.
    func keepUp(width: Int, height: Int, isDecorated: Bool, _ commands: any MTLCommandBuffer) {
        let isSame = asked.width == width && asked.height == height && asked.isDecorated == isDecorated
        asked = (width, height, isDecorated, isSame ? asked.frames + 1 : 0)
        let view = View(width: width, height: height)
        func isEnough(_ painting: Painting?) -> Bool {
            guard let plate = painting?.plate else { return false }
            return plate.isDecorated == isDecorated && plate.view.contains(view)
        }
        if !isEnough(painting) {
            if isEnough(spare) {
                painting = spare
            } else if let bare, isEnough(bare) {
                (painting, spare) = (bare, bare)
            }
        }
        bare = nil

        if shown.isFor(width, height, isDecorated) {
            next = nil
            paused = (paused + 1) % Self.pause
            if paused == 0, !painting.isDone { painting.go(on: paint, commands) }
            return
        }
        if !isEnough(painting) {
            // The decorations have come or gone, or the window is wider than the small picture. Another one is there
            // within some frames.
            if !isEnough(next) { next = try? Self.small(device, isDecorated, around: view) }
        } else {
            if let some = next, !some.plate.isFor(width, height, isDecorated) { next = nil }
            if next == nil, asked.frames >= Self.patience {
                next = try? Self.painting(device, width, height, isDecorated)
            }
        }
        next?.go(on: paint, commands)
        if let done = next, done.canBeShown {
            (painting, next) = (done, nil)
            if !shown.isFor(width, height, isDecorated) { spare = done }
        }
    }

    /// How large a room is painted for a canvas: pixel for pixel, up to a window that fills a MacBook Pro. A 5K one
    /// stretches it by half, instead of 265 MB and a few seconds for what nobody sees from where one sits.
    nonisolated static func size(_ width: Int, _ height: Int) -> (width: Int, height: Int) {
        let share = min((6_000_000 / Double(max(width * height, 1))).squareRoot(), 1)
        return (max(Int(Double(width) * share), 1), max(Int(Double(height) * share), 1))
    }

    /// Rays for each pixel, and how many of them there are in the first picture. A small canvas gets more, because its
    /// pixels are larger.
    nonisolated static func rays(_ plate: Plate) -> (first: Int, all: Int) {
        let pixels = plate.width * plate.height
        let all = pixels < 1_300_000 ? 16 : pixels < 3_000_000 ? 8 : 6
        return (min(max(5_000_000 / pixels, 1), 4), all)
    }

    private nonisolated static func painting(
        _ device: any MTLDevice, _ width: Int, _ height: Int, _ isDecorated: Bool
    ) throws -> Painting {
        let size = size(width, height)
        let plate = try plate(
            device, size.width, size.height, isDecorated, view: View(width: width, height: height))
        let rays = rays(plate)
        return Painting(plate, first: rays.first, of: rays.all)
    }

    nonisolated static func plate(
        _ device: any MTLDevice, _ width: Int, _ height: Int, _ isDecorated: Bool, view: View
    ) throws -> Plate {
        let textures = try formats.enumerated().map { index, format in
            // The last one says where the mirrors look, and half the size is enough for that.
            let share = index == 4 ? 2 : 1
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: (width + share - 1) / share, height: (height + share - 1) / share,
                mipmapped: false)
            (descriptor.usage, descriptor.storageMode) = ([.shaderRead, .shaderWrite], .private)
            guard let texture = device.makeTexture(descriptor: descriptor) else {
                throw VisualizerError.allocationFailed("Hearth room, \(width) × \(height)")
            }
            texture.label = "Hearth room \(index)"
            return texture
        }
        return Plate(
            width: width, height: height, isDecorated: isDecorated, view: view, textures: textures)
    }

    /// One for the time being. It has enough of the room for any window that isn't three and a half times as wide as it
    /// is high, whatever window it was that asked for it.
    private nonisolated static func small(
        _ device: any MTLDevice, _ isDecorated: Bool, around view: View
    ) throws -> Painting {
        let least = View(width: 7, height: 2)
        let low = simd_min(least.corner, view.corner - 0.15 * view.size)
        let high = simd_max(least.corner + least.size * SIMD2(1, 1.25), view.corner + 1.15 * view.size)
        let size = high - low, pixels: Float = 300_000
        let across = (pixels * size.x / size.y).squareRoot()
        let plate = try plate(
            device, Int(across), Int(pixels / across), isDecorated, view: View(corner: low, size: size))
        return Painting(plate, first: 2, of: 2)
    }

    nonisolated static func tiles(_ plate: Plate) -> Int {
        ((plate.width + tile - 1) / tile) * ((plate.height + tile - 1) / tile)
    }

    /// How long a frame may paint, in milliseconds. A piece that takes longer than that has a frame for itself.
    nonisolated static let budget: Float = 2.5

    /// How long a piece takes, in milliseconds, on an M6 that has a few other things to do.
    nonisolated static func cost(_ plate: Plate, _ piece: Piece) -> Float {
        let cost = cost(plate, piece.tile)
        return cost.once + cost.ray * Float(piece.rays)
    }

    /// How long it takes to find out what is in a tile, and then for each ray of its pixels. Needles take many times as
    /// long as a wall. These are averages: where most of a tile is needles it takes twice as long.
    nonisolated static func cost(_ plate: Plate, _ tile: Int) -> (once: Float, ray: Float) {
        let across = (plate.width + Self.tile - 1) / Self.tile
        let place = SIMD2(Float(tile % across), Float(tile / across)) * Float(Self.tile)
        let side = plate.view.size.y / Float(plate.height)
        /// Its corners, as `HearthView` counts: from the bottom.
        let left = plate.view.corner.x + place.x * side
        let top = plate.view.corner.y + plate.view.size.y - place.y * side
        let (right, bottom) = (left + Float(Self.tile) * side, top - Float(Self.tile) * side)
        guard plate.isDecorated else { return (0.05, 0.03) }
        if right > 0.75, left < 2.2, top > 0.2 { return (0.39, 0.36) }
        return left < 1.3 && right > -1.3 && top > 0.75 && bottom < 1.40 ? (0.24, 0.165) : (0.10, 0.055)
    }

    nonisolated static func paint(
        _ plate: Plate, _ pieces: ArraySlice<Piece>, _ pipeline: any MTLComputePipelineState,
        _ commands: any MTLCommandBuffer
    ) {
        // Tiles must not wait for each other. The GPU would run dry at the end of each and take three times as long.
        guard let encoder = commands.makeComputeCommandEncoder(dispatchType: .concurrent) else { return }
        encoder.label = "Hearth room"
        for (index, texture) in plate.textures.enumerated() { encoder.setTexture(texture, index: index) }
        let across = (plate.width + tile - 1) / tile
        for piece in pieces {
            encoder.setBytes(
                of: Order(
                    view: plate.view, canvas: SIMD2(Float(plate.width), Float(plate.height)),
                    corner: SIMD2(UInt32(piece.tile % across * tile), UInt32(piece.tile / across * tile)),
                    decorations: plate.isDecorated ? 1 : 0, before: Float(piece.before),
                    rays: Float(piece.rays)),
                index: 0)
            encoder.dispatch(pipeline, width: tile, height: tile)
        }
        encoder.endEncoding()
    }
}
