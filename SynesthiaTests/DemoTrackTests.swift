import Accelerate
import Foundation
import Testing

@testable import Synesthia

/// The Demo Track as the app plays it, next to what scripts/make_demo_loop.py wrote down about it. Neither is any
/// good without the other: the Song Map is held against these times, and everybody's first beat is one of them.
struct DemoSong {
    nonisolated struct Truth: Decodable {
        struct Section: Decodable {
            let name: String
            let start: Double
        }

        let beats: [Double]
        let bars: [Double]
        let drops: [Double]
        /// The beats that have a kick on them. The break and the Builds have none.
        let kicks: [Double]
        let sections: [Section]
        let length: Double
    }

    let truth: Truth
    private let sound: StereoSound
    var rate: Double { sound.rate }
    var left: [Float] { sound.left }
    var right: [Float] { sound.right }
    var middle: [Float] { sound.middle }

    /// Decoding two minutes takes a moment, so all the tests share one.
    static let shared = Result { try DemoSong() }

    private init() throws {
        truth = try TestSong(name: "demo").decode("truth")
        sound = try StereoSound(contentsOf: #require(DemoTrack.url))
    }

    /// `count` samples from `start` on, as they are heard, which is round and round.
    func heard(_ channel: [Float], from start: Int, count: Int) -> [Float] {
        (start..<start + count).map { channel[($0 + channel.count) % channel.count] }
    }

    func sample(at seconds: Double) -> Int { Int((seconds * rate).rounded()) }

    /// Every bar of one channel.
    func bars(of channel: [Float]) -> [ArraySlice<Float>] {
        let size = middle.count / truth.bars.count
        return truth.bars.indices.map { channel[$0 * size..<($0 + 1) * size] }
    }
}

struct DemoTrackTests {
    let song: DemoSong

    init() throws { song = try DemoSong.shared.get() }

    /// The end of the file is a bar line too, or the loop would stumble. AAC has silence on both ends that must not
    /// be played, so this also says that the decoder leaves it out.
    @Test func itIsAWholeNumberOfBars() throws {
        let truth = song.truth
        #expect(Double(song.middle.count) / song.rate == truth.length)
        let bar = truth.length / Double(truth.bars.count)
        #expect(truth.beats.count == truth.bars.count * 4)
        for (index, start) in truth.bars.enumerated() { #expect(abs(start - Double(index) * bar) < 1e-9) }
        for (index, beat) in truth.beats.enumerated() { #expect(abs(beat - Double(index) * bar / 4) < 1e-9) }
        #expect(truth.length > 115 && truth.length < 125)
    }

    @Test func itHasTheFormItIsMeantToHave() {
        let truth = song.truth
        let names = truth.sections.map(\.name)
        #expect(names == ["intro", "verse", "build", "drop", "break", "build", "drop", "peak", "end"])
        #expect(truth.sections.first?.start == 0)
        #expect(truth.sections.filter { $0.name == "drop" }.map(\.start) == truth.drops)
        #expect(truth.drops.count == 2)
        #expect(truth.sections.allSatisfy { truth.bars.contains($0.start) })
    }

    /// The kick is the same every time and what goes on around it isn't. So the average of all of them is the kick
    /// alone, which shows where it begins, and held against each beat it shows how far that one is off.
    @Test func everyKickFallsOnItsBeat() throws {
        let around = song.sample(at: 0.03)
        let size = song.sample(at: 0.06)
        let beats = song.truth.kicks.map {
            song.heard(song.middle, from: song.sample(at: $0) - around, count: 2 * around + size)
        }
        let sum = beats.reduce([Float](repeating: 0, count: 2 * around + size)) { vDSP.add($0, $1) }
        let average = vDSP.divide(sum, Float(beats.count))
        let loudest = vDSP.maximumMagnitude(average)
        let begins = try #require(average.firstIndex { abs($0) > 0.25 * loudest })
        #expect(abs(begins - around) <= song.sample(at: 0.001))

        let kick = Array(average[around..<around + size])
        for (beat, sound) in zip(song.truth.kicks, beats) {
            let likeness = vDSP.correlate(sound, withKernel: kick)
            let off = Int(vDSP.indexOfMaximum(likeness).0) - around
            #expect(abs(off) <= song.sample(at: 0.005), "the kick at \(beat) s")
        }
    }

    /// The end of the song is heard right before its beginning. There is sound on both sides without a hole, and
    /// from one sample to the next it bends far less there than the drums around it do.
    @Test func theLoopHasNeitherAHoleNorAClick() throws {
        let around = song.sample(at: 0.2)
        let window = song.sample(at: 0.005)
        for channel in [song.left, song.right] {
            let sound = song.heard(channel, from: -around, count: 2 * around)
            let levels = stride(from: 0, through: sound.count - window, by: window / 2).map {
                decibels(sound[$0..<$0 + window])
            }
            #expect(try #require(levels.min()) > -40)
            let steps = vDSP.subtract(sound.dropFirst(), sound.dropLast())
            let bends = vDSP.subtract(steps.dropFirst(), steps.dropLast())
            let here = vDSP.maximumMagnitude(bends[around - 5..<around + 4])
            let nearby = song.sample(at: 0.05)
            #expect(here < vDSP.maximumMagnitude(bends[around - nearby..<around + nearby]) / 3)
        }
        // The first beat of the song has a kick and the last one has none, so that it stands by itself.
        #expect(song.truth.kicks.first == 0)
        #expect(try #require(song.truth.kicks.last) < #require(song.truth.beats.last))
    }

    /// The rule for a Drop (`DropEar` in scripts/songs/first_play.py), with the beats that are true. It is a bar line
    /// on which the bass is 6 dB louder than on any beat of the four bars before, and nearly as loud as ever. The song
    /// is played twice, because the intro must not sound like one after the end.
    @Test func theBassComesBackOnTheDropsAndNowhereElse() throws {
        let truth = song.truth
        let low = Filter.bass(at: song.rate).applied(to: song.middle + song.middle)
        let beat = song.sample(at: truth.beats[1])
        var levels: [Double] = []
        var drops: [Int] = []
        for index in 0..<2 * truth.beats.count {
            let start = index * beat
            let level = max(
                decibels(low[start..<start + beat / 2]), decibels(low[start..<min(start + beat, low.count)]))
            if index % 4 == 0, index >= 16, index - (drops.last ?? -32) >= 32,
                level > levels.suffix(16).max()! + 6, level > levels.max()! - 8
            {
                drops.append(index)
            }
            levels.append(level)
        }
        let known = try truth.drops.map { try #require(truth.beats.firstIndex(of: $0)) }
        #expect(drops == known + known.map { $0 + truth.beats.count })
    }

    /// -13.2 LUFS (ITU-R BS.1770) is what the 32 seconds of 1.4 had. Whoever has set their volume shouldn't have to
    /// do it again.
    @Test func itIsAsLoudAsTheOneInOnePointFour() {
        let weighted = [song.left, song.right].map { Filter.loudness(at: song.rate).applied(to: $0) }
        let size = song.sample(at: 0.4)
        let blocks = stride(from: 0, through: song.middle.count - size, by: size / 4).map { start in
            weighted.reduce(0) { $0 + Double(vDSP.meanSquare($1[start..<start + size])) }
        }
        func loudness(_ blocks: [Double]) -> Double {
            -0.691 + 10 * log10(blocks.reduce(0, +) / Double(blocks.count))
        }
        let heard = blocks.filter { loudness([$0]) > -70 }
        let whole = loudness(heard.filter { loudness([$0]) > loudness(heard) - 10 })
        #expect(abs(whole + 13.2) < 0.7)
    }

    /// The highest sample is 1 dB under full scale. What lies between two samples is a little higher, so there has to
    /// be some room.
    @Test func nothingClips() {
        for channel in [song.left, song.right] { #expect(vDSP.maximumMagnitude(channel) < 0.93) }
    }

    /// The two channels differ enough to look at and never so much that one speaker would lose something.
    @Test func bothChannelsAreThereAndGetAlong() {
        for (bar, (left, right)) in zip(song.bars(of: song.left), song.bars(of: song.right)).enumerated() {
            let balance = decibels(left) - decibels(right)
            #expect(abs(balance) < 2, "bar \(bar)")
            let middle = vDSP.add(left, right)
            let sides = vDSP.subtract(left, right)
            let width = decibels(sides) - decibels(middle)
            #expect(width > -15 && width < -3, "bar \(bar) is \(width) dB wide")
        }
    }
}

nonisolated private func decibels(_ samples: some AccelerateBuffer<Float>) -> Double {
    10 * log10(Double(max(vDSP.meanSquare(samples), 1e-12)))
}

/// Second-order filters in a row.
private struct Filter {
    let coefficients: [Double]

    func applied(to samples: [Float]) -> [Float] {
        var biquad = vDSP.Biquad(
            coefficients: coefficients, channelCount: 1, sectionCount: vDSP_Length(coefficients.count / 5),
            ofType: Float.self)!
        return biquad.apply(input: samples)
    }

    /// 30 to 150 Hz, of the fourth order on both sides, as `Sound` in first_play.py has it.
    static func bass(at rate: Double) -> Filter {
        var all: [Double] = []
        for (isHigh, frequency) in [(true, 30.0), (false, 150.0)] {
            for q in [0.541, 1.307] {
                let w = 2 * Double.pi * frequency / rate
                let alpha = sin(w) / (2 * q)
                let a0 = 1 + alpha
                let side = (isHigh ? 1 + cos(w) : 1 - cos(w)) / 2 / a0
                all += [side, isHigh ? -2 * side : 2 * side, side, -2 * cos(w) / a0, (1 - alpha) / a0]
            }
        }
        return Filter(coefficients: all)
    }

    /// The K-weighting of BS.1770, whose tables are for 48 kHz only, worked out for any rate.
    static func loudness(at rate: Double) -> Filter {
        let shelf = (k: tan(.pi * 1681.974450955533 / rate), q: 0.7071752369554196)
        let gain = pow(10, 3.999843853973347 / 20)
        let knee = pow(gain, 0.4996667741545416)
        let a0 = 1 + shelf.k / shelf.q + shelf.k * shelf.k
        let pass = (k: tan(.pi * 38.13547087602444 / rate), q: 0.5003270373238773)
        let b0 = 1 + pass.k / pass.q + pass.k * pass.k
        return Filter(coefficients: [
            (gain + knee * shelf.k / shelf.q + shelf.k * shelf.k) / a0, 2 * (shelf.k * shelf.k - gain) / a0,
            (gain - knee * shelf.k / shelf.q + shelf.k * shelf.k) / a0, 2 * (shelf.k * shelf.k - 1) / a0,
            (1 - shelf.k / shelf.q + shelf.k * shelf.k) / a0,
            1, -2, 1, 2 * (pass.k * pass.k - 1) / b0, (1 - pass.k / pass.q + pass.k * pass.k) / b0,
        ])
    }
}
