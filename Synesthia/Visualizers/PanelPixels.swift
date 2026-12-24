import AppKit
import IOKit.graphics

/// How many of a screen's backing pixels its panel can really show.
///
/// With a display on a scaled setting, macOS draws the desktop larger than the
/// panel and shrinks the result to fit. A 15" MacBook Air out of the box looks
/// like 1710 × 1107 and is drawn at 3420 × 2214 for a panel of 2880 × 1864; a
/// 4K monitor that looks like 2560 × 1440 is drawn at 5120 × 2880. That is
/// worth it for text. A visualizer would be computing 1.4 or 1.8 times the
/// pixels anyone sees, so the canvas stops at the panel's own resolution.
enum PanelPixels {

    /// The panel's pixels per backing pixel along each axis: 1 when the two
    /// match, less in a scaled mode.
    static func scale(of screen: NSScreen) -> CGFloat {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let display = screen.deviceDescription[key] as? CGDirectDisplayID else { return 1 }
        // Without this option the list leaves out the panel's own mode on
        // some displays.
        let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
        let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
        return scale(
            points: screen.frame.size, backingScale: screen.backingScaleFactor,
            native: modes.filter { $0.ioFlags & UInt32(kDisplayModeNativeFlag) != 0 }
                .map { CGSize(width: $0.pixelWidth, height: $0.pixelHeight) })
    }

    /// The arithmetic, apart from the display it is asked about. `native` is
    /// every mode the display calls its own; a projector or a virtual display
    /// may have none, and then the backing store is all there is to go by.
    static func scale(points: CGSize, backingScale: CGFloat, native: [CGSize]) -> CGFloat {
        // An unscaled display already draws one pixel per pixel, whatever its
        // firmware claims.
        guard backingScale > 1, points.width > 0, points.height > 0,
            let panel = native.max(by: { $0.width * $0.height < $1.width * $1.height })
        else { return 1 }
        let backing = (long: max(points.width, points.height), short: min(points.width, points.height))
        // Longest side against longest side, so a display on its side is
        // measured the right way round. The smaller ratio is the one that
        // fits: a mode of another shape is letterboxed.
        let fit = min(
            max(panel.width, panel.height) / (backing.long * backingScale),
            min(panel.width, panel.height) / (backing.short * backingScale))
        return min(max(fit, 0.5), 1)
    }
}
