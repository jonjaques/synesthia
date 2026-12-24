import Metal
import MetalKit

/// Where a visualizer puts its picture: the screen's drawable nearly always, and
/// a texture while one visualizer fades into another (see `Crossfade`).
///
/// A visualizer can't tell which it got, and doesn't have to. Drawing straight to
/// the drawable whenever nothing is fading is what keeps a crossfade free for the
/// rest of the time: a texture in between would cost every frame a copy of the
/// whole canvas.
struct FrameTarget {
    let width: Int
    let height: Int
    private let source: () -> MTLTexture?

    init(_ view: MTKView) {
        width = Int(view.drawableSize.width)
        height = Int(view.drawableSize.height)
        source = { [weak view] in view?.currentDrawable?.texture }
    }

    init(_ texture: MTLTexture) {
        width = texture.width
        height = texture.height
        source = { texture }
    }

    /// The texture to draw the finished picture into.
    ///
    /// **Ask for it last**, after encoding every pass that doesn't need it. The
    /// screen has only a few drawables, and this blocks until Core Animation has
    /// one to spare.
    func texture() -> MTLTexture? { source() }

    /// A pass over that texture, which has to be asked for just as late. A
    /// picture that covers every pixel needs no clearing first.
    func pass(clear: Bool = true) -> MTLRenderPassDescriptor? {
        guard let texture = texture() else { return nil }
        return .offscreen(
            [texture], clear: clear ? MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1) : nil)
    }
}
