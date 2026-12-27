import AVFoundation
import Accelerate
import Foundation

/// What a visualizer would be told each frame, computed from a file, the app's own analyzer, and either what
/// first_play.py says about the song or the analysis of all of it.
nonisolated struct U {
    var time: Float = 0, dt: Float = 1 / 60, w: Float = 1, h: Float = 1
    var beat: Float = 0, beatPhase: Float = 0, barPhase: Float = 0, bar: Float = 0
    var beatInBar: Float = 0, bpm: Float = 120, bass: Float = 0, mid: Float = 0
    var treble: Float = 0, level: Float = 0, flux: Float = 0, centroid: Float = 0
    var energy: Float = 0, build: Float = 0, drop: Float = 0, section: Float = 0
    var vocal: Float = 0, drum: Float = 0, bassI: Float = 0, other: Float = 0
    var kick: Float = 0, hat: Float = 0, beats: Float = 0, secPhase: Float = 0
    var sinceBeat: Float = 0, toBeat: Float = 0, perBar: Float = 4, frame: Float = 0
    var sinceDrop: Float = 99, toDrop: Float = 99, sinceBar: Float = 0, strength: Float = 1
    /// Which beat of its bar the count's beat `n` is, seen from the bar that is playing. 0 is the first.
    func inBar(_ n: Int) -> Int {
        let bar = max(Int(perBar), 1)
        return ((n - Int(floor(beats)) + Int(beatInBar)) % bar + bar) % bar
    }
}

nonisolated final class Song {
    let sr: Double, L: [Float], R: [Float], dur: Double
    var beats: [Double] = [], bars: [Double] = [], sections: [(Double, Double)] = [],
        pace: [(Double, Double, Double)] = []
    var act: [String: [Float]] = [:]
    /// Every value of first_play.py, 60 times a second. Empty when the whole song is known.
    var firstPlay: [String: [Float]] = [:]
    var bpm = 120.0
    let fps = 60.0
    // per 60 Hz frame
    var bands: [[Float]] = [], snap: [(Float, Float, Float, Float, Float, Float, Float, Float)] = []
    /// `beat` as the app would have it, on a first play. A beat of the count sets off a pulse, as strong as
    /// `strength` is at that moment. Without a beat a Hit does, at full strength. At least 340 ms lie between
    /// two, whichever they come from.
    var pulses: [Float] = []

    /// `without` takes the bass (0), the middle (1) or the treble (2) out of the sound. To compare such songs
    /// the Analyzer must not even out how loud they are, or one without bass gets more of everything else.
    init(wav: String, json: String, evened: Bool = true, without third: Int? = nil) throws {
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: wav))
        let fmt = f.processingFormat
        let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: b)
        sr = fmt.sampleRate
        let n = Int(b.frameLength)
        dur = Double(n) / sr
        let rate = sr
        let channels = [0, fmt.channelCount > 1 ? 1 : 0].map { channel in
            let sound = Array(UnsafeBufferPointer(start: b.floatChannelData![channel], count: n))
            return third.map { Self.cut($0, from: sound, rate: rate) } ?? sound
        }
        (L, R) = (channels[0], channels[1])
        let o =
            try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: json)))
            as! [String: Any]
        func t(_ x: Any) -> Double {
            let d = x as! [String: Any]
            return (d["value"] as! NSNumber).doubleValue / (d["timescale"] as! NSNumber).doubleValue
        }
        func r(_ x: Any) -> (Double, Double) {
            if let a = x as? [Any] {
                let s = t(a[0])
                return (s, s + t(a[1]))
            }
            let d = x as! [String: Any]
            let s = t(d["start"]!)
            return (s, s + t(d["duration"]!))
        }
        firstPlay = (o["firstPlay"] as? [String: [NSNumber]] ?? [:]).mapValues { $0.map(\.floatValue) }
        if let rh = o["rhythm"] as? [String: Any] {
            beats = (rh["beats"] as! [Any]).map(t)
            bars = (rh["bars"] as! [Any]).map(t)
            bpm = (rh["beatsPerMinute"] as? NSNumber)?.doubleValue ?? 120
        }
        if let s = o["structure"] as? [String: Any] { sections = (s["sections"] as! [Any]).map(r) }
        if let p = o["pace"] as? [String: Any] {
            pace = (p["ranges"] as! [Any]).map {
                let d = $0 as! [String: Any]
                let q = r(d["range"]!)
                return (q.0, q.1, (d["value"] as! NSNumber).doubleValue)
            }
        }
        if let i = o["instrumentActivity"] as? [String: Any], let a = i["activity"] {
            if let d = a as? [String: Any] {
                for (k, v) in d {
                    act[k] = (v as! [Any]).map { (($0 as! [String: Any])["value"] as! NSNumber).floatValue }
                }
            }
        }
        // the app's analyzer, hop by hop, sampled at 60 Hz
        let an = AudioAnalyzer()
        an.setAutoGainEnabled(evened)
        var mono = [Float](repeating: 0, count: n)
        for i in 0..<n { mono[i] = 0.5 * (L[i] + R[i]) }
        let frames = Int(dur * fps)
        var fed = 0
        mono.withUnsafeBufferPointer { p in
            for k in 0..<frames {
                let until = Int(Double(k) / fps * sr)
                while fed + 512 <= until {
                    an.append(p.baseAddress! + fed, count: 512, sampleRate: sr)
                    fed += 512
                }
                let s = an.latest()
                bands.append(s.bands)
                snap.append((s.bass, s.mid, s.treble, s.level, s.flux, s.centroid, s.beat, s.trebleBeat))
            }
        }
        guard let count = firstPlay["beats"], let strength = firstPlay["strength"], count.count >= frames
        else { return }
        guard strength.contains(where: { $0 > 0 }) else {
            followHits(frames)
            return
        }
        var since: Float = 99
        var height: Float = 0
        for k in 0..<frames {
            since += Float(1 / fps)
            let isBeat = k > 0 && floor(count[k]) > floor(count[k - 1])
            let isHit = snap[k].6 > (k > 0 ? snap[k - 1].6 : 0)
            // A beat falls between two frames, so its pulse has already run for a moment in the first one.
            let late = isBeat ? (count[k] - floor(count[k])) * firstPlay["period"]![k] : 0
            if strength[k] > 0 ? isBeat : isHit, since - late >= 0.34 {
                since = late
                height = strength[k] > 0 ? strength[k] : 1
            }
            pulses.append(height * exp(-since * 7))
        }
    }
    /// When nobody listens for the beat, which is what `first_play.py` makes of an empty list of Readings, the
    /// count goes by the Hits. Each one takes it to its next beat within 50 ms. In between it goes on at the
    /// pace of the last few and waits short of the beat after. Two seconds without a Hit, and it runs freely.
    private func followHits(_ frames: Int) {
        let dt = Float(1 / fps)
        var count: Float = 0, goal: Float = 0, period: Float = 0.5, since: Float = 99
        var section: Float = 0, sinceSection: Float = 0
        let names = [
            "beats", "period", "strength", "bar", "beat_in_bar", "bar_phase", "section", "section_phase",
        ]
        for name in names { firstPlay[name] = [] }
        for k in 0..<frames {
            since += dt
            sinceSection += dt
            if snap[k].6 > (k > 0 ? snap[k - 1].6 : 0), since >= 0.34 {
                if since < 1 { period += 0.3 * (since - period) }
                goal = floor(count) + 1
                since = 0
                if sinceSection >= 30 { (section, sinceSection) = (section + 1, 0) }
            }
            if count < goal {
                count = min(goal, count + 20 * dt)
            } else if since < 2 {
                count = min(count + dt / period, goal + 0.95)
            } else {
                count += dt / period
            }
            let bar = floor(count / 4)
            let values = [
                count, period, since < 2 ? 1 : 0, bar, floor(count) - 4 * bar, count / 4 - bar, section,
                min(sinceSection / 30, 0.999),
            ]
            for (name, value) in zip(names, values) { firstPlay[name]!.append(value) }
            pulses.append(exp(-since * 7))
        }
    }
    /// The sound without everything up to 240 Hz, or up to 2 kHz, or above. It goes through the filters
    /// forward and backward, so that nothing moves in time.
    private static func cut(_ third: Int, from sound: [Float], rate: Double) -> [Float] {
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
    func last(_ a: [Double], _ t: Double) -> Int {
        var lo = -1
        var hi = a.count
        while hi - lo > 1 {
            let m = (lo + hi) / 2
            if a[m] <= t { lo = m } else { hi = m }
        }
        return lo
    }
    /// Beats since the first one, continuous, also past both ends.
    func beatTime(_ t: Double) -> Double {
        let i = min(max(last(beats, t), 0), beats.count - 2)
        return Double(i) + (t - beats[i]) / (beats[i + 1] - beats[i])
    }
    func time(ofBeat b: Double) -> Double {
        let i = min(max(Int(floor(b)), 0), beats.count - 2)
        return beats[i] + (b - Double(i)) * (beats[i + 1] - beats[i])
    }
    var drops: [Double] {
        var d: [Double] = []
        for i in 1..<max(1, pace.count) where pace[i].2 > pace[i - 1].2 * 1.7 { d.append(pace[i].0) }
        return d
    }
    func uniforms(_ t: Double) -> U {
        var u = firstPlay.isEmpty ? known(t) : heard(t)
        u.time = Float(t)
        let k = min(max(Int((t * fps).rounded()), 0), snap.count - 1)
        let s = snap[k]
        u.bass = s.0
        u.mid = s.1
        u.treble = s.2
        u.level = s.3
        u.flux = s.4
        u.centroid = s.5
        u.kick = s.6
        u.hat = s.7
        u.frame = Float(k)
        if !pulses.isEmpty { u.beat = pulses[k] }
        return u
    }
    /// A first play.
    private func heard(_ t: Double) -> U {
        func at(_ name: String) -> Float {
            let values = firstPlay[name]!
            return values[min(max(Int((t * fps).rounded()), 0), values.count - 1)]
        }
        var u = U()
        let period = at("period")
        u.bpm = 60 / period
        u.beats = at("beats")
        u.beatPhase = u.beats - floor(u.beats)
        u.sinceBeat = u.beatPhase * period
        u.toBeat = period - u.sinceBeat
        u.strength = at("strength")
        u.bar = at("bar")
        u.beatInBar = at("beat_in_bar")
        u.perBar = at("beats_per_bar")
        u.barPhase = at("bar_phase")
        u.sinceBar = (u.beatInBar + u.beatPhase) * period
        u.energy = at("energy")
        u.build = at("build")
        u.sinceDrop = at("since_drop")
        u.drop = exp(-u.sinceDrop * 0.9)
        u.section = at("section")
        u.secPhase = at("section_phase")
        u.vocal = at("vocal")
        u.drum = at("drum")
        u.bassI = at("bass")
        u.other = at("other")
        return u
    }
    /// A song that is known from beginning to end.
    private func known(_ t: Double) -> U {
        var u = U()
        u.bpm = Float(bpm)
        let bt = beatTime(t)
        let bi = floor(bt)
        u.beats = Float(bt)
        u.beatPhase = Float(bt - bi)
        let per = 60 / bpm
        u.sinceBeat = Float((bt - bi) * per)
        u.toBeat = Float((bi + 1 - bt) * per)
        u.beat = exp(-u.sinceBeat * 7)
        let m = max(0, last(bars, t))
        u.bar = Float(m)
        if m + 1 < bars.count {
            u.barPhase = Float(max(0, (t - bars[m]) / (bars[m + 1] - bars[m])))
            u.sinceBar = Float(t - bars[m])
            u.perBar = Float(((bars[m + 1] - bars[m]) / per).rounded())
        }
        u.beatInBar = floor(u.barPhase * u.perBar)
        if let s = sections.lastIndex(where: { $0.0 <= t }) {
            u.section = Float(s)
            u.secPhase = Float((t - sections[s].0) / (sections[s].1 - sections[s].0))
        }
        let mx = pace.map(\.2).max() ?? 1
        if let p = pace.last(where: { $0.0 <= t }) { u.energy = Float(p.2 / mx) }
        if let d = drops.last(where: { $0 <= t }) {
            u.sinceDrop = Float(t - d)
            u.drop = exp(-u.sinceDrop * 0.9)
        }
        if let d = drops.first(where: { $0 > t }) {
            u.toDrop = Float(d - t)
            if let p = pace.last(where: { $0.0 <= t }), d - p.0 > 0 {
                u.build = Float(max(0, 1 - (d - t) / min(d - p.0, 16)))
            }
        }
        func a(_ n: String) -> Float {
            guard let v = act[n], !v.isEmpty else { return 0 }
            return v[min(max(Int(t * 20), 0), v.count - 1)]
        }
        u.vocal = a("vocal")
        u.drum = a("drum")
        u.bassI = a("bass")
        u.other = a("other")
        return u
    }
}
