import Accelerate
import Foundation

/// Takes a third of the spectrum out of a song. The bass ends where the Analyzer's does, and the middle ends
/// between its middle and its treble.
nonisolated enum Filters {
    /// The sound without everything up to 240 Hz, or up to 2 kHz, or above. It goes through the filters
    /// forward and backward, so that nothing moves in time.
    static func cut(_ third: Int, from sound: [Float], rate: Double) -> [Float] {
        func part(_ frequency: Double, above: Bool) -> [Float] {
            let w = 2 * Double.pi * frequency / rate
            let sections = [0.541, 1.307].flatMap { q -> [Double] in
                let (alpha, cosine) = (sin(w) / (2 * q), cos(w))
                let side = (above ? 1 + cosine : 1 - cosine) / 2
                let middle = above ? -1 - cosine : 1 - cosine
                return [side, middle, side, -2 * cosine, 1 - alpha].map { $0 / (1 + alpha) }
            }
            func filter(_ x: [Float]) -> [Float] {
                var filter = vDSP.Biquad(
                    coefficients: sections, channelCount: 1, sectionCount: 2, ofType: Float.self)!
                return filter.apply(input: x)
            }
            return filter(filter(sound).reversed()).reversed()
        }
        switch third {
        case 0: return vDSP.subtract(sound, part(240, above: false))
        case 1: return vDSP.add(part(240, above: false), part(2000, above: true))
        default: return vDSP.subtract(sound, part(2000, above: true))
        }
    }
}
