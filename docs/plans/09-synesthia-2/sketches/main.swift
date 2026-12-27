import Foundation
import Metal

// sketches <names,comma | all> <song.wav> <song.json> <outdir> <width> <height> <mode> <times…>
//
// <song.json> is an analysis of the whole song, or what first_play.py wrote.
//
// mode  a number          seconds of warm-up, then one PNG for each time given
//       cost  <t>         GPU time of a frame, median of 60, from second t on
//       check <t> <dur> <warm-up>   how much of it follows the beat and when it does, and whether it
//                                   flashes, for WCAG 2.2 and for macOS's own detector
//       bands <t> <dur> <warm-up>   how bright it is, and how much of it changes when the bass, the
//                                   middle or the treble goes out of the sound at <t>
//       video <t> <dur> <warm-up>   numbered PNGs at 60 fps, or raw BGRA frames on stdout if <outdir> is "-"

nonisolated func mainRun() throws {
    var a = Array(CommandLine.arguments.dropFirst())
    var names = a.removeFirst().split(separator: ",").map(String.init)
    if names == ["all"] {
        names = registry.map(\.0).filter { !$0.hasPrefix("strobe") && !$0.hasPrefix("pulse") }
    }
    let wav = a.removeFirst()
    let js = a.removeFirst()
    let out = a.removeFirst()
    let W = Int(a.removeFirst())!
    let H = Int(a.removeFirst())!
    let mode = a.removeFirst()
    let ts = a.map { Double($0)! }
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let shaders = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter
    { $0.pathExtension == "metal" && $0.lastPathComponent != "Common.metal" }.sorted { $0.path < $1.path }
    let src = try ([dir.appendingPathComponent("Common.metal")] + shaders).map {
        try String(contentsOf: $0, encoding: .utf8)
    }.joined(separator: "\n")
    var song = try Song(wav: wav, json: js)
    // The same song as it is, and without its bass, its middle or its treble.
    let versions =
        mode == "bands" ? try [nil, 0, 1, 2].map { try Song(wav: wav, json: js, evened: false, without: $0) } : []
    // The true beats, for a song that a script wrote.
    let truth =
        (try? Data(
            contentsOf: URL(fileURLWithPath: wav.replacingOccurrences(of: ".wav", with: "-truth.json"))))
        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["beats"] as? [Double]
    func trueBeat(_ t: Double) -> Double? {
        guard let truth, let next = truth.firstIndex(where: { $0 > t }), next > 0 else { return nil }
        return Double(next - 1) + (t - truth[next - 1]) / (truth[next] - truth[next - 1])
    }
    for n in names {
        guard let ty = registry.first(where: { $0.0 == n })?.1 else {
            print("no \(n)")
            continue
        }
        var k = try Kit(source: src, w: W, h: H)
        var p = ty.init(k)
        func step(_ t: Double, wait: Bool) -> Double {
            k.feed(song, t)
            k.cmd = k.q.makeCommandBuffer()!
            let x = p.frame(k)
            k.post(x, bloom: p.bloom)
            k.cmd.commit()
            if wait {
                k.cmd.waitUntilCompleted()
                if let e = k.cmd.error { print("GPU error \(n): \(e)") }
                return (k.cmd.gpuEndTime - k.cmd.gpuStartTime) * 1000
            }
            return 0
        }
        if mode == "cost" {
            var c: [Double] = []
            for i in 0..<100 {
                let x = step(ts[0] + Double(i) / 60, wait: true)
                if i >= 40 { c.append(x) }
            }
            c.sort()
            print(
                String(
                    format: "%@ %dx%d GPU ms per frame: median %.2f, p95 %.2f; GPU memory %.0f MB", n, W, H,
                    c[c.count / 2],
                    c[Int(Double(c.count) * 0.95)], Double(k.dev.currentAllocatedSize) / 1e6))
            continue
        }
        if mode == "check" {
            var flashes = FlashMeter()
            var beat = BeatMeter()
            let detector = MacDetector(width: W, height: H)
            for i in 0..<Int((ts[1] + ts[2]) * 60) {
                let t = ts[0] - ts[2] + Double(i) / 60
                _ = step(t, wait: true)
                guard t >= ts[0] else { continue }
                var d = [UInt8](repeating: 0, count: W * H * 4)
                k.out.getBytes(&d, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
                flashes.add(d, width: W, height: H)
                detector.add(d)
                beat.add(
                    d, width: W, height: H, beat: trueBeat(t) ?? Double(k.u.beats), sinceDrop: k.u.sinceDrop)
            }
            let (inStep, patches) = (flashes.inStep(), flashes.inPatches())
            let red = max(inStep.red, patches.red)
            let flashing = max(inStep.light, patches.light, red) > 0.25 || detector.strongest > 10
            let share = beat.share()
            let lag = beat.lag(period: truth.map { ($0[20] - $0[4]) / 16 } ?? 60 / Double(k.u.bpm))
            print(
                String(
                    format: "%@: beat %@ (%.2f, %+.0f ms, %.2f at a wrong tempo), flash %@ (%.0f%% of 10° "
                        + "in step, %.0f%% in patches, red %.0f%%, macOS %.0f of 100)", n,
                    share.beat < 0.4 ? "WEAK" : abs(lag) > 0.05 ? "OFF" : "ok", share.beat, lag * 1000,
                    share.wrong, flashing ? "FAILS" : "ok", inStep.light * 100,
                    patches.light * 100, red * 100, detector.strongest))
            continue
        }
        if mode == "bands" {
            // The same seconds four times: as they are, and with a third of the spectrum gone.
            let runs = try versions.map { version in
                k = try Kit(source: src, w: W, h: H)
                p = ty.init(k)
                return (0..<Int((ts[1] + ts[2]) * 60)).compactMap { i -> [Float]? in
                    let t = ts[0] - ts[2] + Double(i) / 60
                    song = t >= ts[0] ? version : versions[0]
                    _ = step(t, wait: true)
                    guard t >= ts[0] else { return nil }
                    var d = [UInt8](repeating: 0, count: W * H * 4)
                    k.out.getBytes(&d, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
                    return BeatMeter.cells(d, width: W, height: H)
                }
            }
            let cells = runs[0][0].count
            let brightness = runs[0].joined().reduce(0, +) / Float(runs[0].count * cells)
            // How much the twentieth of the picture changes that changes most.
            let changed = runs.dropFirst().map { run in
                let changes = (0..<cells).map { cell in
                    zip(run, runs[0]).reduce(0) { $0 + abs($1.0[cell] - $1.1[cell]) } / Float(run.count)
                }
                return changes.sorted().suffix(cells / 20).reduce(0, +) / Float(cells / 20)
            }
            print(
                String(
                    format: "%@: brightness %.0f%%, without bass %.1f%%, middle %.1f%%, treble %.1f%%", n,
                    brightness * 100, changed[0] * 100, changed[1] * 100, changed[2] * 100))
            continue
        }
        if mode == "video" {  // ts: start, duration -> numbered frames
            var i = 0
            var t = ts[0] - ts[2]
            while t < ts[0] + ts[1] {
                _ = step(t, wait: true)
                if t >= ts[0] - 1e-6 {
                    if out == "-" {
                        var d = [UInt8](repeating: 0, count: W * H * 4)
                        k.out.getBytes(
                            &d, bytesPerRow: W * 4, from: MTLRegionMake2D(0, 0, W, H), mipmapLevel: 0)
                        d.withUnsafeBytes { _ = fwrite($0.baseAddress!, 1, $0.count, stdout) }
                    } else {
                        k.save("\(out)/\(n)-\(String(format: "%05d", i)).png")
                    }
                    i += 1
                }
                t += 1 / 60.0
            }
            continue
        }
        let warm = Double(mode) ?? 6
        var t = ts[0] - warm
        for (i, stop) in ts.enumerated() {
            if stop - t > warm + 0.1 { t = stop - warm }
            while t < stop - 1e-6 {
                _ = step(t, wait: true)
                t += 1 / 60.0
            }
            _ = step(stop, wait: true)
            k.save("\(out)/\(n)-\(i).png")
            t = stop + 1 / 60.0
        }
        print("\(n) done")
    }
}
try mainRun()
