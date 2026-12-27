import AppKit
import Observation

/// Works out the colors of the cover that is showing, for the palette Cover.
///
/// The frame loop asks once per frame. That way it doesn't matter where a cover comes
/// from, and nobody who fetches one has to know that somebody wants its colors.
@Observable
final class CoverReader {
    /// Nil while there is no cover.
    private(set) var colors: CoverColors?

    @ObservationIgnored private var artwork: NSImage?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var missingSince: Double?

    /// Between two songs there is no cover until a Player has sent the next one, which can
    /// take three seconds. For so long the last colors stay, or every new song would put the
    /// visualizer's default palette on the canvas for a moment.
    static let patience = 4.0

    /// `artwork` is the cover that is showing now. One that was there in the last frame
    /// costs nothing.
    func look(at artwork: NSImage?, now: Double) {
        guard let artwork else {
            guard self.artwork != nil else { return }
            let since = missingSince ?? now
            missingSince = since
            if now - since >= Self.patience { forget() }
            return
        }
        missingSince = nil
        guard artwork !== self.artwork else { return }
        reading?.cancel()
        self.artwork = artwork
        // This only hands out the image. Decoding it, which takes the time, is left to
        // whoever draws it first.
        guard let image = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            colors = nil
            return
        }
        reading = Task {
            let colors = await Self.colors(of: image)
            if !Task.isCancelled { self.colors = colors }
        }
    }

    private func forget() {
        reading?.cancel()
        artwork = nil
        colors = nil
    }

    @concurrent
    private nonisolated static func colors(of image: CGImage) async -> CoverColors? { CoverColors(of: image) }
}
