import Foundation
import Testing
import simd

@testable import Synesthia

/// Tests for the street behind the glass in Rain: where its lights are, what they listen to, and that the
/// shaders agree about it.
@MainActor @Suite(.takesTurns)
struct RainStreetTests {
    private static let street = RainStreet()

    /// What Swift writes into a field is what the shader reads out of the one with the same name.
    private static func check<Value: BitwiseCopyable>(
        _ value: Value, _ type: String, stride: Int, _ names: [String: String] = [:]
    ) throws {
        #expect(MemoryLayout<Value>.stride == stride)
        var value = value
        withUnsafeMutableBytes(of: &value) { bytes in
            let floats = bytes.bindMemory(to: Float.self)
            for index in floats.indices { floats[index] = Float(index + 1) }
        }
        let fields = Mirror(reflecting: value).children.map { ($0.label!, $0.value) }
        let named = fields.enumerated().map { index, field in
            let name = names[field.0] ?? field.0
            return "x == \(index) ? float4(f.\(name)\(field.1 is SIMD2<Float> ? ", 0.0, 0.0" : "")) : "
        }
        let answers = try SharedShader.answers(
            named.joined() + "float4(0.0)", fields.indices.map { (VizUniforms(), Float($0)) },
            in: SharedShader.File("Rain.metal", type, [value]))
        for ((name, value), answer) in zip(fields, answers) {
            let expected: SIMD4<Float> =
                switch value {
                case let four as SIMD4<Float>: four
                case let two as SIMD2<Float>: SIMD4(two.x, two.y, 0, 0)
                default: SIMD4(repeating: try #require(value as? Float))
                }
            #expect(answer == expected, "\(type).\(name)")
        }
    }

    @Test func theStructsAreLaidOutLikeTheShaders() throws {
        try Self.check(RainNight.Frame(), "RainFrame", stride: 160)
        try Self.check(Self.street.lights[0], "RainLight", stride: 64)
        try Self.check(Self.street.houses[0], "RainHouse", stride: 32)
        try Self.check(Self.street.towers[0], "RainTower", stride: 16, ["half": "reach"])
        try Self.check(Self.street.wires[0], "RainWire", stride: 16)
        try Self.check(
            RainPane.Shape(at: .zero, tail: .zero, radius: 0, stretch: 0, seed: 0), "RainDrop", stride: 32)
        try Self.check(RainVisualizer.View(aspect: 1, pixel: 1, blur: 1), "RainView", stride: 16)
    }

    /// The numbers that both sides have.
    @Test func theShadersKnowTheSameStreet() throws {
        let kinds: [RainStreet.Kind] = [
            .lamp, .window, .shop, .sign, .bulb, .signal, .far, .front, .back, .car, .person, .board, .post,
            .beam, .ahead,
        ]
        let names = [
            "Lamp", "Window", "Shop", "Sign", "Bulb", "Signal", "Far", "Front", "Back", "Car", "Person",
            "Board", "Post", "Beam", "Ahead",
        ]
        let first = names.enumerated().map { "x == \($0) ? float4(kRainKind\($1)) : " }.joined()
        let numbers = [
            "kRainEye": RainStreet.eye, "kRainWall": RainStreet.wall, "kRainCurb": RainStreet.curb,
            "kRainLampStep": RainStreet.lampStep, "kRainLampStart.x": RainStreet.lampStart.x,
            "kRainLampStart.y": RainStreet.lampStart.y, "kRainLampAt.x": RainStreet.lampAt.x,
            "kRainLampAt.y": RainStreet.lampAt.y, "kRainCrossing": RainStreet.crossing,
            "kRainWires": Float(Self.street.wires.count), "kRainBeam": RainStreet.beam,
            "kRainRain": Float(RainVisualizer.Opt.rain), "kRainLights": Float(RainVisualizer.Opt.lights),
            "kRainWind": Float(RainVisualizer.Opt.wind),
        ].sorted { $0.key < $1.key }
        let second = numbers.enumerated().map { "x == \(100 + $0) ? float4(\($1.key)) : " }.joined()
        let questions = kinds.indices.map { Float($0) } + numbers.indices.map { Float(100 + $0) }
        let answers = try SharedShader.answers(
            first + second + "float4(-1.0)", questions.map { (VizUniforms(), $0) },
            in: SharedShader.File("Rain.metal", "float", [Float(0)]))
        #expect(answers.map(\.x) == kinds.map(\.rawValue) + numbers.map(\.value))
    }

    /// The street is drawn once, for every chair and every window. At 32:9 one looks furthest to the side, and in a
    /// narrow window furthest up and down.
    @Test func theStreetIsWideEnough() throws {
        let reach = try SharedShader.answers(
            "float4(kRainReach, kRainRise, 0.0)", [(VizUniforms(), 0)],
            in: SharedShader.File("Rain.metal", "float", [Float(0)]))[0]
        for chair in RainNight.places {
            for aspect: Float in [0.5, 1, 1.6, 32 / 9] {
                let lens = chair.z * RainNight.fit(aspect: aspect)
                let side = abs(chair.x) * min(aspect / 1.6, 1)
                #expect((aspect / 2 + side + 0.01) / lens < reach.x, "\(chair) \(aspect)")
                #expect((0.5 - chair.y) / lens < reach.z, "\(chair) \(aspect)")
                #expect((0.5 + chair.y) / lens < -reach.y, "\(chair) \(aspect)")
            }
        }
    }

    /// A pane hangs on a wall that runs away from the window: its far edge is shorter than the near one. This is what
    /// the shader makes of the numbers of a light, and it has to be where the pane is.
    @Test(arguments: [-1, 1] as [Float]) func aPaneIsAsHighAsItIsFarToTheSide(side: Float) {
        let (y, z, along, up) = (Float(1.75), Float(9), Float(1.1), Float(1.25))
        let light = RainStreet.hanging(
            side, y, z, along: along, up: up, .shop, .one, place: 0, band: 0, power: 1, seed: 0)
        for (edge, depth) in [(side, z - along), (-side, z + along)] {
            for top: Float in [-1, 1] {
                let x = edge * light.size.x
                let at = SIMD2(
                    light.at.x + x,
                    light.at.y + top * light.size.y * (1 + x / light.at.x) + light.skew * x)
                let there = SIMD2(side * RainStreet.wall, y + top * up - RainStreet.eye) / depth
                #expect(simd_distance(at, there) < 1e-4, "\(at) \(there)")
            }
        }
    }

    /// The houses that the lights of the towers hide behind are the ones that the shader draws.
    @Test func aHouseHidesTheSameOnBothSides() throws {
        var dice = RainStreet.Dice(3)
        let slopes = (0..<400).map { _ in SIMD2(dice.roll(-1.6...1.6), dice.roll(-0.1...0.6)) }
        let answers = try SharedShader.answers(
            "float4(rainHit(float2(x, u.level), structs, \(Self.street.houses.count)).house)",
            slopes.map { slope in
                var u = VizUniforms()
                u.level = slope.y
                return (u, slope.x)
            }, in: SharedShader.File("Rain.metal", "RainHouse", Self.street.houses))
        for (slope, answer) in zip(slopes, answers) {
            #expect((answer.x >= 0) == RainStreet.isHidden(slope, by: Self.street.houses), "\(slope)")
        }
        #expect(answers.contains { $0.x >= 0 } && answers.contains { $0.x < 0 })
    }

    /// Every street that an evening can have.
    @Test(arguments: RainEvening.streets) func itIsTheSameStreetEveryTime(seed: UInt32) {
        let (street, again) = (RainStreet(seed: seed), RainStreet(seed: seed))
        #expect(again.lights == street.lights && again.houses == street.houses)
        #expect(again.lamps == street.lamps)
        #expect(again.towers == street.towers && again.wires == street.wires)
        // Each is two triangles, twice in every frame.
        #expect((300...1100).contains(street.lights.count), "\(street.lights.count)")
        for other in RainEvening.streets where other != seed {
            #expect(RainStreet(seed: other).lights != street.lights)
        }
        // Whatever stands in front is drawn last.
        for (light, next) in zip(street.lights, street.lights.dropFirst()) {
            #expect(light.depth >= next.depth)
        }
        for light in street.lights where light.kind == RainStreet.Kind.far.rawValue {
            #expect(!RainStreet.isHidden(light.at, by: street.houses))
        }
    }

    /// The street is the spectrum: bass in the large lights next to the window, treble in the small ones far
    /// away.
    @Test func bassIsNearAndTrebleIsFar() {
        let lit =
            Self.street.lights + Self.street.lamps.filter { $0.kind != RainStreet.Kind.post.rawValue }
        func mean(_ depths: Range<Float>) -> Float {
            let bands = lit.filter { depths.contains($0.depth) }.map(\.band)
            return bands.reduce(0, +) / Float(bands.count)
        }
        let means = [mean(4..<14), mean(14..<40), mean(40..<120), mean(120..<230), mean(230..<700)]
        #expect(means[0] < 0.2 && means[4] > 0.75, "\(means)")
        #expect(zip(means, means.dropFirst()).allSatisfy { $0 < $1 }, "\(means)")
        #expect(lit.allSatisfy { (0...1).contains($0.band) && $0.power > 0 })
    }

    /// Music has less and less the higher up one listens. A far light makes more of the little that it hears,
    /// and silence and full loudness are the same for all of them.
    @Test func farLightsListenMoreClosely() throws {
        var u = VizUniforms()
        u.sensitivity = 1
        func heard(_ loudness: Float) throws -> [Float] {
            try SharedShader.answers(
                "float4(rainHeard(u, structs, x))", [0.02, 0.4, 0.7, 0.95].map { (u, $0) },
                in: SharedShader.File("Rain.metal", "float", [Float](repeating: loudness, count: 64))
            ).map(\.x)
        }
        #expect(try heard(0) == [0, 0, 0, 0])
        #expect(try heard(1).allSatisfy { abs($0 - 1) < 0.001 })
        let quiet = try heard(0.2)
        #expect(zip(quiet, quiet.dropFirst()).allSatisfy { $0 < $1 }, "\(quiet)")
        #expect(quiet[0] < 0.15 && quiet[3] > 0.6, "\(quiet)")
    }

    /// A car that drives away lights the road ahead of it, and one that comes the road in front of the window.
    @Test func theLightOfACarIsWhereItLooks() throws {
        let depth: Float = 20
        // None of them is right on an edge, where another GPU rounds the other way.
        let places = stride(from: Float(2.5), through: 40, by: 1).map { $0 }
        func road(_ to: Float) throws -> [Float] {
            try SharedShader.answers(
                "float4(rainBeam(float2(2.3, -kRainEye) / x, 2.3, \(depth), \(to), 0.0))",
                places.map { (VizUniforms(), $0) }, in: SharedShader.File("Rain.metal", "float", [Float(0)])
            ).map(\.x)
        }
        let (ahead, back) = (try road(1), try road(-1))
        for (z, (ahead, back)) in zip(places, zip(ahead, back)) {
            #expect((ahead > 0) == (z > depth && z < depth + RainStreet.beam), "\(z): \(ahead)")
            #expect((back > 0) == (z < depth && z > depth - RainStreet.beam), "\(z): \(back)")
        }
        #expect(ahead[20] > 0.2 && back[16] > 0.2, "\(ahead[20]) and \(back[16])")
        let kinds = [true, false].map { isComing in
            RainNight.beams(of: RainNight.Car(isComing: isComing, z: 30, speed: 9, seed: 0.5)).map(\.kind)
        }
        #expect(
            kinds == [
                [RainStreet.Kind.beam.rawValue],
                [RainStreet.Kind.ahead.rawValue, RainStreet.Kind.beam.rawValue],
            ])
    }

    /// The light of a beat is on its side of the street, comes down it, and is gone before the next one.
    @Test func theLightOfABeatRunsDownTheStreet() throws {
        var frame = RainNight.Frame()
        /// How bright it is on the left, that long after a Pulse.
        func light(_ age: Float, side: Float = -1, depth: Float = 14) throws -> Float {
            (frame.pulseAge[0], frame.pulseLight[0], frame.pulseSide[0]) = (age, 1, side)
            return try SharedShader.answers(
                "float4(rainPulse(f, -1.0, x))", [(VizUniforms(), depth)],
                in: SharedShader.File("Rain.metal", "RainFrame", [frame]))[0].x
        }
        #expect(try light(0.04) > 0.65 && light(0.04, side: 0) > 0.65 && light(0.04, side: 1) < 0.15)
        #expect(try light(0.5) < 0.08)
        // Far away it is later.
        #expect(try light(0.04, depth: 120) == 0 && light(0.2, depth: 120) > 0.5)
    }

    /// The Option Lights is how large a light is that is out of focus.
    @Test func theOptionLightsIsHowLargeTheyAre() throws {
        let view = SharedShader.File(
            "Rain.metal", "RainView", [RainVisualizer.View(aspect: 1.6, pixel: 0.001, blur: 1)])
        let sizes = try SharedShader.answers(
            "float4(rainCircle(u, f, x))",
            ([0.5, 1, 1.6] as [Float]).map { lights in
                var u = VizUniforms()
                u[parameter: RainVisualizer.Opt.lights] = lights
                return (u, 14)
            }, in: view
        ).map(\.x)
        #expect(
            sizes[1] > 0.03 && abs(sizes[0] / sizes[1] - 0.5) < 0.01 && abs(sizes[2] / sizes[1] - 1.6) < 0.01)
    }

    /// The wet road shows a light below the horizon, and further down the nearer it is.
    @Test func theRoadMirrorsWhatIsAboveIt() {
        let (near, far) = (
            RainStreet.mirror(y: 7.4, half: 0.2, z: 20), RainStreet.mirror(y: 7.4, half: 0.2, z: 80)
        )
        #expect(near.at < far.at && far.at < 0)
        #expect(near.half > far.half && far.half > 0)
        // Its foot is at the foot of the light, and a higher light reaches further toward the window.
        #expect(RainStreet.mirror(y: 1, half: 0.2, z: 20).at > near.at)
    }
}
