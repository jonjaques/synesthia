import Foundation
import Testing

@testable import Synesthia

/// The Song Map that the app brings along for its Demo Track. `make demo-map` writes it, with the app's own rules and
/// what Music Understanding says about the finished file. Whoever starts Synesthia for the first time gets this one,
/// so nothing here may take Music Understanding, except for the last two tests.
nonisolated struct DemoMapTests {
    let truth: DemoSong.Truth
    let file: URL
    let map: SongMap

    /// A map by other rules counts as none. The app would have the Demo Track analyzed then and say nothing about it, so
    /// every one of these fails when `SongMap.version` has gone up and the map is still the old one.
    init() throws {
        truth = try DemoSong.shared.get().truth
        file = try #require(DemoTrack.url)
        map = try #require(
            SongMapper().bundledMap(of: file),
            "The Demo Track has no map, or one by older rules. Run `make demo-map`.")
    }

    /// Within 5 ms of what scripts/make_demo_loop.py wrote down, and as many of each. One more at the end would be the
    /// first beat of the next round, and then a loop had that one twice.
    @Test func itIsRight() {
        for (name, heard, written) in [
            ("beats", map.beats, truth.beats), ("bars", map.bars, truth.bars),
            ("drops", map.drops, truth.drops),
            ("sections", map.sections, truth.sections.map(\.start)),
        ] {
            #expect(heard.count == written.count, "\(name)")
            for (heard, written) in zip(heard, written) { #expect(abs(heard - written) < 0.005, "\(name)") }
        }
        #expect(map.length == truth.length)
        // The way up to a Drop is the Build before it. The bass can have gone a little sooner.
        let builds = truth.sections.filter { $0.name == "build" }.map(\.start)
        #expect(map.builds.count == builds.count)
        for (heard, written) in zip(map.builds, builds) {
            #expect(heard <= written + 0.005 && heard > written - 2)
        }
    }

    /// Makes the map again out of what Music Understanding said, which lies next to the truth. That notices when somebody
    /// has changed a rule and forgot to count `SongMap.version` up, and when there is a new song next to an old map.
    @Test func itIsMadeByTheRulesOfToday() throws {
        let sound = try MonoFile(file)
        let made = try #require(
            SongMapper.map(
                of: TestSong(name: "demo").analysis(), levels: SongMapper.levels(of: sound),
                length: sound.length))
        #expect(made.beats == map.beats && made.bars == map.bars && made.sections == map.sections)
        #expect(made.drops == map.drops && made.builds == map.builds && made.playing == map.playing)
        // Apple's decoder can differ in the last bit.
        #expect(zip(made.loudness, map.loudness).allSatisfy { abs($0 - $1) < 0.05 })
    }

    /// It adds next to nothing to the app.
    @Test func itTakesNoRoom() throws {
        #expect(try map.propertyList().count < 20_000)
    }

    // MARK: - With Music Understanding

    /// An update of macOS can hear the song differently. Then `make demo-map` says what has changed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func musicUnderstandingStillSaysSo() async throws {
        let made = try #require(await SongMapper().map(of: file))
        #expect(made.isOfTheSameSong(as: map) && made.bars.count == map.bars.count)
        for (now, before) in [
            (made.sections, map.sections), (made.drops, map.drops), (made.builds, map.builds),
        ] {
            #expect(now.count == before.count)
            for (now, before) in zip(now, before) { #expect(abs(now - before) < 0.005) }
        }
    }

    /// The app holds Readings against every map, and puts one aside that they contradict. None may contradict this one:
    /// not over the first notes, not in the break, where nobody drums, and not across the loop point.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func noReadingContradictsIt() async throws {
        let sound = try StereoSound(contentsOf: file)
        let rounds = sound.middle + sound.middle.prefix(Int(20 * sound.rate))
        var known = KnownSong(map, number: 1, at: SongPlace(position: 0, time: 0), repeats: true)
        var heard = SongSound()
        var end = 0
        for time in [4, 10, 16, 52, 58, 64, 70, 76, 124, 130, 136] {
            let start = end
            end = Int(Double(time) * sound.rate)
            rounds.withUnsafeBufferPointer {
                heard.append(
                    $0.baseAddress! + start, count: end - start, sampleRate: sound.rate,
                    at: Double(start) / sound.rate)
            }
            let reading = try await MusicUnderstandingReader().read(heard.window())
            #expect(known.hold(reading.beats, clockFits: true) != .misses, "after \(time) s")
        }
        // The second round may be too young in one of them.
        #expect(known.fitting >= 10)
    }
}
