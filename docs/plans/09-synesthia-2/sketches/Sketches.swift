import Foundation
import Metal

/// One sketch. `frame` encodes a whole frame and returns the HDR picture; the kit adds bloom and tone mapping.
nonisolated protocol Sketch {
    init(_ k: Kit)
    func frame(_ k: Kit) -> MTLTexture
    var bloom: Bool { get }
}
nonisolated extension Sketch { var bloom: Bool { true } }

nonisolated final class Mycelium: Sketch {
    let n = 1_200_000
    var a: MTLTexture, b: MTLTexture
    let ag, dep: MTLBuffer
    let o: MTLTexture
    var first = true
    init(_ k: Kit) {
        a = k.tex(k.W, k.H)
        b = k.tex(k.W, k.H)
        o = k.tex(k.W, k.H)
        ag = k.buf(n * 16)
        dep = k.buf(k.W * k.H * 12)
    }
    func frame(_ k: Kit) -> MTLTexture {
        if first {
            k.cs("mycSeed", bufs: [ag], n)
            first = false
        }
        k.cs("mycStep", [a], bufs: [ag, dep], n)
        k.cs("mycBlur", [a, b], bufs: [dep], k.W, k.H)
        swap(&a, &b)
        k.fs("mycShow", to: o, [a])
        return o
    }
}
nonisolated final class EventHorizon: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W / 2, k.H / 2) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("holeFS", to: o)
        return o
    }
}
nonisolated final class Ferrofluid: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W, k.H) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("ferroFS", to: o)
        return o
    }
}

nonisolated final class Ink: Sketch {
    var v: [MTLTexture], p: [MTLTexture], d: [MTLTexture]
    let dv, o: MTLTexture
    var bloom: Bool { false }
    init(_ k: Kit) {
        let w = 384
        let h = 216
        v = [k.tex(w, h, .rg16Float), k.tex(w, h, .rg16Float)]
        p = [k.tex(w, h, .r16Float), k.tex(w, h, .r16Float)]
        dv = k.tex(w, h, .r16Float)
        d = [k.tex(k.W * 2 / 3, k.H * 2 / 3), k.tex(k.W * 2 / 3, k.H * 2 / 3)]
        o = k.tex(k.W, k.H)
    }
    func frame(_ k: Kit) -> MTLTexture {
        let w = v[0].width
        let h = v[0].height
        k.cs("inkForce", [v[0], v[1]], w, h)
        k.cs("inkDiv", [v[1], dv], w, h)
        for _ in 0..<22 {
            k.cs("inkJac", [p[0], dv, p[1]], w, h)
            p.swapAt(0, 1)
        }
        k.cs("inkGrad", [v[1], p[0], v[0]], w, h)
        k.cs("inkDye", [d[0], v[0], d[1]], d[0].width, d[0].height)
        d.swapAt(0, 1)
        k.fs("inkShow", to: o, [d[0]])
        return o
    }
}
nonisolated final class Kaleido: Sketch {
    var t: [MTLTexture]
    let o: MTLTexture
    init(_ k: Kit) {
        t = [k.tex(k.W, k.H), k.tex(k.W, k.H)]
        o = k.tex(k.W, k.H)
    }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("kalStep", to: t[1], [t[0], k.wave])
        t.swapAt(0, 1)
        k.fs("kalShow", to: o, [t[0]])
        return o
    }
}
nonisolated final class NightDrive: Sketch {
    let o, z: MTLTexture
    init(_ k: Kit) {
        o = k.tex(k.W, k.H)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: k.W, height: k.H, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .private
        z = k.dev.makeTexture(descriptor: d)!
    }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("driveSky", to: o)
        k.draw("driveVS", "driveFS", to: o, n: 88 * 110 * 6, [k.hist], clear: false, depth: z)
        return o
    }
}
nonisolated final class Silk: Sketch {
    var t: [MTLTexture]
    let o: MTLTexture, b: MTLBuffer
    init(_ k: Kit) {
        t = [k.tex(k.W, k.H), k.tex(k.W, k.H)]
        o = k.tex(k.W, k.H)
        b = k.buf(k.W * k.H * 12)
    }
    func frame(_ k: Kit) -> MTLTexture {
        k.cs("silkGo", bufs: [b], 140_000)
        k.fs("silkAcc", to: t[1], [t[0]], bufs: [b])
        t.swapAt(0, 1)
        k.fs("silkShow", to: o, [t[0]])
        return o
    }
}
nonisolated struct Op { var a = SIMD4<Float>(), b = SIMD4<Float>() }
nonisolated func hsh(_ i: Int) -> Float {
    var v = UInt32(truncatingIfNeeded: i) &* 747_796_405 &+ 2_891_336_453
    v = ((v >> ((v >> 28) + 4)) ^ v) &* 277_803_737
    return Float((v >> 22) ^ v) / Float(UInt32.max)
}
nonisolated final class Marbling: Sketch {
    let o: MTLTexture, ops, n: MTLBuffer
    var bloom: Bool { false }
    init(_ k: Kit) {
        o = k.tex(k.W, k.H)
        ops = k.buf(32 * 200)
        n = k.buf(4)
    }
    // What a beat was like when it came: its place in the bar, a build that keeps the comb away, a Drop that
    // brings one long stroke.
    private var places: [Int: Int] = [:], builds: [Int: Bool] = [:], drops: [Int: Bool] = [:]
    func frame(_ k: Kit) -> MTLTexture {
        // Apart from that, the whole picture is a function of the beat count.
        let b = Double(k.u.beats)
        let last = Int(floor(b))
        if builds[last] == nil {
            builds[last] = k.u.build > 0.15
        }
        if k.u.sinceDrop < 0.4, drops[last] == nil, drops[last - 1] == nil { drops[last] = true }
        let span = 44
        var l: [Op] = []
        let as_ = Float(k.W) / Float(k.H)
        for i in max(0, last - span)...max(0, last) {
            let age = b - Double(i)
            let place = places[i] ?? k.u.inBar(i)
            places[i] = place
            // The area eases in and not the radius, or most of the change would come 70 ms after the beat.
            let g = Float((1 - pow(1 - min(age / 0.55, 1), 3)).squareRoot())
            let fade = Float(min(1, max(0, (Double(span) - age) / 8)))
            let a = Float(i) * 2.39996
            let r = 0.72 * sqrtf(hsh(i * 3 + 1))
            let c = SIMD2<Float>(cosf(a) * r * as_ * 0.82, sinf(a) * r)
            // Two rings of paint. With three, a waltz at 140 BPM flashes.
            for j in 0..<2 {
                l.append(
                    Op(
                        a: SIMD4(
                            c.x, c.y, (0.30 - Float(j) * 0.12) * g * (0.75 + 0.5 * hsh(i * 5)),
                            Float((i / 4 * 2 + j) % 7)), b: SIMD4(0, fade, 0, 0)))
            }
            if drops[i] == true {
                // Over two bars, or it drags so many stripes past every spot that they flash.
                let s = Float(1 - pow(1 - min(age / 8, 1), 3))
                l.append(Op(a: SIMD4(0, 0, 1.5 * s, 0.30), b: SIMD4(1, 0, 0.94, 0.34)))
                l.append(Op(a: SIMD4(0, 0, 3.4 * s, 0.62), b: SIMD4(2, 0, 0, 0)))
            } else if place == Int(k.u.perBar) - 1, builds[i] != true {
                let q = Float(i / 4) * 1.1
                let m = SIMD2<Float>(cosf(q), sinf(q))
                let s = Float(age < 2.5 ? 1 - pow(1 - age / 2.5, 3) : 1)
                if (i / 4) % 3 == 2 {
                    l.append(
                        Op(
                            a: SIMD4((hsh(i) - 0.5) * 1.6, (hsh(i + 1) - 0.5) * 0.9, 2.6 * s, 0.34),
                            b: SIMD4(2, 0, 0, 0)))
                } else {
                    for t in -3...3 {
                        l.append(
                            Op(
                                a: SIMD4(
                                    -m.y * Float(t) * 0.42, m.x * Float(t) * 0.42,
                                    0.30 * s * (t % 2 == 0 ? 1 : -1), 0.085), b: SIMD4(1, 0, m.x, m.y)))
                    }
                }
            }
        }
        l = Array(l.suffix(200))
        _ = l.withUnsafeBytes { memcpy(ops.contents(), $0.baseAddress!, $0.count) }
        n.contents().storeBytes(of: Int32(l.count), as: Int32.self)
        k.fs("marbleFS", to: o, bufs: [ops, n])
        return o
    }
}
nonisolated final class Fireworks: Sketch {
    var s: [MTLTexture]
    let o, now: MTLTexture, sh: MTLBuffer
    init(_ k: Kit) {
        s = [k.tex(480, 270), k.tex(480, 270)]
        o = k.tex(k.W, k.H)
        now = k.tex(k.W, k.H)
        sh = k.buf(32 * 48)
    }
    func frame(_ k: Kit) -> MTLTexture {
        let u = k.u
        let per = 60 / Double(u.bpm)
        let b = Double(u.beats)
        var l: [SIMD4<Float>] = []
        let as_ = Float(k.W) / Float(k.H)
        // Through a build rockets climb and hang there, more with every bar. The Drop opens all of them.
        let hanging = u.sinceDrop < 3.2 ? 10 : Int(u.build * 16)
        for j in 0..<hanging {
            let x = (Float(j * 7 % 10) - 4.5) / 4.5 * as_ * 0.86
            let y = 0.30 + 0.42 * hsh(j * 5 + 3)
            l.append(SIMD4(x, y, u.sinceDrop < 3.2 ? u.sinceDrop : -0.001, hsh(j * 5)))
            l.append(SIMD4(hsh(j * 5 + 1), 0.95, Float(j % 3), 1))
        }
        for i in Int(floor(b - 3.2 / per))...Int(ceil(b + 1.3 / per)) where i >= 0 {
            let since = Float((b - Double(i)) * per)
            let big = u.inBar(i) == 0
            let busy = u.energy > 0.75
            // As many on every beat, and larger ones on the first of a bar. With three there, nobody saw the beat.
            let cnt = u.build > 0.05 ? (big ? 1 : 0) : busy ? 2 : 1
            for j in 0..<cnt {
                let q = i * 17 + j * 5
                let x = (hsh(q) - 0.5) * as_ * 1.45
                l.append(SIMD4(x, 0.16 + 0.52 * hsh(q + 1), since, hsh(q + 2)))
                l.append(
                    SIMD4(
                        hsh(i / 4 * 7 + j), (big ? 0.80 : 0.50) * (busy ? 1.1 : 0.9),
                        Float((i / 4 + j + (big ? 0 : 1)) % 4), 0.95 + 0.3 * hsh(q + 3)))
            }
        }
        l = Array(l.prefix(96))
        while l.count < 96 { l.append(SIMD4(repeating: 0)) }
        _ = l.withUnsafeBytes { memcpy(sh.contents(), $0.baseAddress!, $0.count) }
        k.draw("fwVS", "fwFS", to: now, n: 420 * 14, inst: 48, bufs: [sh], prim: .point, add: true)
        k.fs("fwSmoke", to: s[1], [s[0], now])
        s.swapAt(0, 1)
        k.fs("fwShow", to: o, [now, s[0]], bufs: [sh])
        return o
    }
}
nonisolated final class Cymatics: Sketch {
    let n = 900_000
    let g, b: MTLBuffer
    var t: [MTLTexture]
    let o: MTLTexture
    var first = true
    init(_ k: Kit) {
        g = k.buf(n * 8)
        b = k.buf(k.W * k.H * 4)
        t = [k.tex(k.W, k.H, .r16Float), k.tex(k.W, k.H, .r16Float)]
        o = k.tex(k.W, k.H)
    }
    func frame(_ k: Kit) -> MTLTexture {
        if first {
            k.cs("cymSeed", bufs: [g], n)
            first = false
        }
        k.cs("zero", bufs: [b], k.W * k.H)
        k.cs("cymStep", bufs: [g, b], n)
        k.fs("cymAcc", to: t[1], [t[0]], bufs: [b])
        t.swapAt(0, 1)
        k.fs("cymShow", to: o, [t[0]], bufs: [b])
        return o
    }
}
nonisolated final class LaserShow: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W * 2 / 3, k.H * 2 / 3) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("laserFS", to: o)
        return o
    }
}
nonisolated final class Murmuration: Sketch {
    let n = 130_000
    let b, g: MTLBuffer
    let f, o: MTLTexture
    var first = true
    var bloom: Bool { false }
    init(_ k: Kit) {
        b = k.buf(n * 32)
        g = k.buf(72 * 40 * 28 * 16)
        f = k.tex(72, 40, .rgba16Float, d: 28)
        o = k.tex(k.W, k.H)
    }
    func frame(_ k: Kit) -> MTLTexture {
        if first {
            k.cs("murSeed", bufs: [b], n)
            first = false
        }
        k.cs("zero", bufs: [g], 72 * 40 * 28 * 4)
        k.cs("murDep", bufs: [b, g], n)
        k.cs("murField", [f], bufs: [g], 72, 40, 28)
        k.cs("murStep", [f], bufs: [b], n)
        k.fs("murSky", to: o)
        k.draw("murVS", "murFS", to: o, n: n, bufs: [b], prim: .point, clear: false, alpha: true)
        return o
    }
}
nonisolated final class Pulsar: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W, k.H) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("pulsarFS", to: o, [k.hist])
        return o
    }
}
nonisolated final class Lissajous: Sketch {
    var t: [MTLTexture]
    let o: MTLTexture
    init(_ k: Kit) {
        t = [k.tex(k.W, k.H, .r16Float), k.tex(k.W, k.H, .r16Float)]
        o = k.tex(k.W, k.H)
    }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("phoFade", to: t[1], [t[0]])
        t.swapAt(0, 1)
        k.draw(
            "phoVS", "phoFS", to: t[0], n: 4, inst: 6000, bufs: [k.xy], prim: .triangleStrip, add: true,
            clear: false)
        k.fs("phoShow", to: o, [t[0]])
        return o
    }
}
nonisolated final class Cathedral: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W / 2, k.H / 2) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("cathFS", to: o)
        return o
    }
}
nonisolated final class Medusa: Sketch {
    let o: MTLTexture
    init(_ k: Kit) { o = k.tex(k.W / 2, k.H / 2) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("medusaFS", to: o)
        return o
    }
}
nonisolated final class Rain: Sketch {
    let c, o: MTLTexture
    var m: [MTLTexture] = []
    init(_ k: Kit) {
        c = k.tex(k.W / 2, k.H / 2)
        o = k.tex(k.W, k.H)
        var w = k.W / 4
        var h = k.H / 4
        for _ in 0..<3 {
            m.append(k.tex(w, h))
            w /= 2
            h /= 2
        }
    }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs("rainCity", to: c)
        k.fs("fsDown", to: m[0], [c])
        k.fs("fsDown", to: m[1], [m[0]])
        k.fs("fsDown", to: m[2], [m[1]])
        k.fs("rainShow", to: o, [c, m[2]])
        return o
    }
}
nonisolated class Flat: Sketch {
    let o: MTLTexture
    var f: String { "strobe5FS" }
    var bloom: Bool { false }
    required init(_ k: Kit) { o = k.tex(k.W, k.H) }
    func frame(_ k: Kit) -> MTLTexture {
        k.fs(f, to: o)
        return o
    }
}
nonisolated final class Flat2: Flat { override var f: String { "pulseFS" } }
nonisolated final class Flat3: Flat { override var f: String { "strobeCornerFS" } }
nonisolated final class Flat4: Flat { override var f: String { "strobeGrayFS" } }
nonisolated final class Flat5: Flat { override var f: String { "strobeRedFS" } }
nonisolated final class Flat6: Flat { override var f: String { "strobeStripesFS" } }
nonisolated final class Flat7: Flat { override var f: String { "pulseOnBeatFS" } }
nonisolated final class Flat8: Flat { override var f: String { "pulseLateFS" } }
nonisolated final class Flat9: Flat { override var f: String { "strobeRed15FS" } }
nonisolated final class Flat10: Flat { override var f: String { "strobeStripes15FS" } }

nonisolated(unsafe) var registry: [(String, Sketch.Type)] = [
    ("mycelium", Mycelium.self), ("event-horizon", EventHorizon.self), ("ferrofluid", Ferrofluid.self),
    ("ink", Ink.self), ("kaleido", Kaleido.self), ("night-drive", NightDrive.self), ("silk", Silk.self),
    ("marbling", Marbling.self), ("fireworks", Fireworks.self), ("cymatics", Cymatics.self),
    ("laser-show", LaserShow.self), ("murmuration", Murmuration.self), ("pulsar", Pulsar.self),
    ("lissajous", Lissajous.self), ("cathedral", Cathedral.self), ("medusa", Medusa.self), ("rain", Rain.self),
    ("strobe-5hz", Flat.self), ("pulse", Flat2.self), ("strobe-corner", Flat3.self),
    ("strobe-gray", Flat4.self), ("strobe-red", Flat5.self), ("strobe-stripes", Flat6.self),
    ("strobe-red-15hz", Flat9.self), ("strobe-stripes-15hz", Flat10.self),
    ("pulse-on-beat", Flat7.self), ("pulse-late", Flat8.self),
]
