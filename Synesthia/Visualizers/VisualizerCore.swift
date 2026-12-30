import Foundation
import Metal
import Observation
import SwiftUI
import Synchronization
import simd

// MARK: - Shared uniforms
// Layout must match `VizUniforms` in Shared.h exactly
// (currently 80 floats / 320 bytes). Both sides now assert it: the test
// `VizUniformsTests` pins the Swift layout and a `static_assert` in
// Shared.h pins the MSL one, so a one-sided edit fails the build or the
// test suite instead of silently shifting every field into the wrong shader
// variable.

/// The per-frame constants handed to every shader ("uniforms" in graphics
/// jargon: values that are the same for every pixel/vertex of a draw call).
/// Built fresh each frame by `FrameComposer` from the clock, the latest
/// `AudioSnapshot`, and the user's tuning, then copied verbatim into GPU
/// memory — which is why the Swift struct and the MSL struct must stay
/// byte-identical: the GPU just reinterprets these bytes as its own struct.
///
/// Growing this struct is the supported way to give every visualizer a new
/// input. Two rules: **append to the end** (inserting in the middle shifts
/// every later field) and update the byte count in both files plus
/// `VizUniformsTests`. The option block `p0…p15` is the one exception — it is
/// deliberately contiguous so the shaders can declare it as `float p[16]` and
/// index it, which is what lets a *generic* shader host (the data-only plugin
/// idea in docs/roadmap.md) map a plugin's declared options onto slots
/// without knowing their names.
struct VizUniforms {
    /// Drawable size in pixels; shaders use it to correct for aspect ratio.
    var resolution = SIMD2<Float>(0, 0)
    /// Seconds since this canvas was made, also those in which nobody saw it. After a day a Float has steps
    /// of 1/128 s left, so whatever scrolls needs a clock of its own that starts over.
    var time: Float = 0
    /// Seconds since the previous frame (clamped; see MetalVisualizerView).
    var dt: Float = 0
    // Audio features copied from AudioSnapshot (see AudioAnalyzer.swift for
    // what each one means). All roughly 0...1.
    var bass: Float = 0
    var mid: Float = 0
    var treble: Float = 0
    var level: Float = 0
    /// The Pulse. It starts on a beat at `beatStrength`, or on a Hit at 1 while there is
    /// no beat to go by, and falls to a third within 0.16 s. There are never more than three in
    /// a second. The bass itself is `kick`.
    var beat: Float = 0
    // User tuning from the options popover.
    var sensitivity: Float = 1
    var speed: Float = 1
    /// The index of the palette to draw with, as a float (uniform blocks hold
    /// floats; the shader rounds it back to an int). Never `Palettes.cover` while
    /// there is no cover, see `VisualizerDescriptor.palette(for:cover:)`.
    var palette: Float = 0
    // The visualizer's own options, each in the slot it names — 16 consecutive
    // floats, which is byte-identical to the `float p[16]` the shaders index.
    // Read them through `subscript(parameter:)` rather than by name.
    var p0: Float = 0
    var p1: Float = 0
    var p2: Float = 0
    var p3: Float = 0
    var p4: Float = 0
    var p5: Float = 0
    var p6: Float = 0
    var p7: Float = 0
    var p8: Float = 0
    var p9: Float = 0
    var p10: Float = 0
    var p11: Float = 0
    var p12: Float = 0
    var p13: Float = 0
    var p14: Float = 0
    var p15: Float = 0
    // Finer-grained audio features (named sub-bands and transients).
    var subBass: Float = 0
    var lowMid: Float = 0
    var highMid: Float = 0
    var presence: Float = 0
    var air: Float = 0
    var trebleBeat: Float = 0
    var flux: Float = 0
    var centroid: Float = 0
    // Per-frame state the host derives once so no visualizer has to keep it
    // itself. `beat`/`trebleBeat` are *envelopes* that decay smoothly, so
    // "one started in this frame" is not something a shader can see; these
    // two are 1 on that frame and 0 otherwise, which is
    // exactly what a simulation kernel needs to apply an impulse (a GPU
    // kernel has no memory of the previous frame's envelope).
    var beatHit: Float = 0
    var trebleHit: Float = 0
    /// Pulses since this canvas was made, for anything that does something else each time. It says
    /// nothing about the bar. That is what `beatInBar` is for.
    var beatCount: Float = 0
    /// Frames rendered since this canvas was made, wrapped well inside float precision.
    /// Useful as a per-frame seed for hashes and temporal dithering.
    var frame: Float = 0
    /// 1 when the system Reduce Motion setting is on. The host already damps
    /// the transient features (see `FrameComposer.calm`), but some
    /// effects can only be toned down structurally — a particle sim's
    /// turbulence, a strobe — so they get told outright.
    var reduceMotion: Float = 0
    /// Ramps 0 → 1 over the first moments after this visualizer was built, when
    /// there was nothing on the canvas before it: at launch, or after a lost
    /// frame. One that takes over from another starts at 1, because the
    /// crossfade is its entrance.
    var intro: Float = 1
    // Where the music is, from `SongMoment`. Without the Beat Clock the Hits lead the
    // Count, and all of it means the same.
    /// The Count: beats so far, with the way to the next one behind the point. It never
    /// jumps or goes back. After two hours a Float has steps of 1/1000 beat left, so
    /// what glides takes `beatPhase`.
    var beats: Float = 0
    var beatPhase: Float = 0
    /// How strong anything may be that a beat sets off, 0 while there is none to go by.
    var beatStrength: Float = 0
    /// Which one of its bar this beat is, from 0. The Count says nothing about that: beat
    /// 8 needn't begin a bar. For other beats than this one there is `inBar` in Shared.h.
    var beatInBar: Float = 0
    var beatsPerBar: Float = 4
    var bar: Float = 0
    var barPhase: Float = 0
    var bpm: Float = 120
    /// How many of the last three Readings fit, 0 to 1. It is 0 only while there is no beat to
    /// go by (`SongMoment.isOnTheBeat`), and otherwise never less than `leastConfidence`, so
    /// that a visualizer can go by that. `beatStrength` doesn't tell, because it is up where
    /// the Hits lead as well.
    var clockConfidence: Float = 0
    // What the song is doing. All but `section` are at rest where nobody knows, see `SongMoment`.
    /// How much is going on, 0 to 1.
    var energy: Float = 0
    /// How far a Build has come, 0 to 1. On a first play a Drop comes at about a half.
    var build: Float = 0
    /// 1 on a Drop, and a third of that 1.2 s later.
    var drop: Float = 0
    /// In beats. What isn't known is far away, so a shader needs no second case for it.
    var sinceDrop: Float = Self.farAway
    var toDrop: Float = Self.farAway
    /// Sections so far. It always counts something: another song at least, and by Hits
    /// half a minute.
    var section: Float = 0
    /// The way through this one, 0 to 1.
    var sectionPhase: Float = 0
    /// How much each of them is playing, 0 to 1. They follow the song by seconds.
    var vocal: Float = 0
    var drum: Float = 0
    var bassLine: Float = 0
    var other: Float = 0
    /// The Analyzer's bass Envelope as it is, and 1 on the frame of every Hit. For what
    /// means the bass itself, whether or not that is on the beat.
    var kick: Float = 0
    var kickHit: Float = 0
    // The colors of the cover, four times red, green and blue: `cover` here and
    // `coverColor` in Shared.h.
    var cover0: Float = 0
    var cover1: Float = 0
    var cover2: Float = 0
    var cover3: Float = 0
    var cover4: Float = 0
    var cover5: Float = 0
    var cover6: Float = 0
    var cover7: Float = 0
    var cover8: Float = 0
    var cover9: Float = 0
    var cover10: Float = 0
    var cover11: Float = 0
    /// Where nobody knows of a Drop, the bass that comes back after a quieter part has to do (`Rise`). 1 on that frame,
    /// and the seconds since then. It never comes while there is a beat to go by.
    var riseHit: Float = 0
    var sinceRise: Float = Self.farAway
    /// 1 where somebody listens for the beat, whether or not there is one yet, and 0 where there are only the Hits.
    /// `energy` counts the drums as well then, and is lower: a loud song has about a half until the first Reading
    /// hears them. `clockConfidence` doesn't tell, because music without a beat has none either.
    var listens: Float = 0
    /// 1 where a Rise has stood for the last Drop already. In a long break the clock can lose the beat and find it again
    /// when the bass is back. Then it looks through what it has missed and hears the Drop, however late that is, as long as
    /// there is sound of it. Whoever takes a Rise for a Drop asks `isDrop(after:)`, or it would burst twice within a second.
    /// It is the same for everybody on the canvas. Whoever has come on since the Rise has no burst for this Drop, because
    /// the one that is fading out has just had it.
    var hadRise: Float = 0

    /// What `sinceDrop`, `toDrop` and `sinceRise` read while nobody knows of one.
    static let farAway: Float = 1000
    /// What `clockConfidence` reads at least while there is a beat to go by.
    static let leastConfidence: Float = 0.1

    private static let coverKeyPaths: [WritableKeyPath<VizUniforms, Float>] = [
        \.cover0, \.cover1, \.cover2, \.cover3, \.cover4, \.cover5,
        \.cover6, \.cover7, \.cover8, \.cover9, \.cover10, \.cover11,
    ]

    /// The four colors in those twelve floats, or black without a cover. Where the palette
    /// is Own they are four of the visualizer's, and that palette runs through them.
    var cover: CoverColors {
        get {
            let floats = Self.coverKeyPaths.map { self[keyPath: $0] }
            func color(_ index: Int) -> SIMD3<Float> { SIMD3(floats[(3 * index)..<(3 * index + 3)]) }
            return CoverColors(color(0), color(1), color(2), color(3))
        }
        set {
            for (index, path) in Self.coverKeyPaths.enumerated() {
                self[keyPath: path] = newValue[index / 3][index % 3]
            }
        }
    }

    /// The palette as the shaders see it (`paletteWave` in Shared.h), for what the CPU
    /// colors.
    var paletteWave: PaletteWave { Palettes.wave(Int(palette + 0.5), through: cover) }

    /// Whether a Drop comes with this frame, by the `sinceDrop` of the one before, for whoever takes a Rise for one as
    /// well. Whoever doesn't asks `SongMoment.isDrop`, or this Drop would pass without anything.
    nonisolated func isDrop(after before: Float) -> Bool {
        hadRise < 0.5 && SongMoment.isDrop(sinceDrop, after: before)
    }

    /// Whether the clock hears a Drop in this frame that a Rise has stood for already, however long ago that was. It begins
    /// a Section as well. Whoever has changed the scene since that Rise has the one of this Section.
    nonisolated func isDropOfRise(after before: Float) -> Bool {
        hadRise > 0.5 && sinceDrop < before - 0.5
    }

    /// Whether something that was so many seconds ago came with the last Rise or after it. The two are counted up in
    /// other places, so some frames are left between them.
    nonisolated func isSinceRise(_ seconds: Float) -> Bool { seconds < sinceRise + 0.2 }

    /// The option slots, by number. They are stored properties
    /// rather than a Swift array because the layout has to match MSL's
    /// `float p[16]` byte for byte, and this table is how the host fills them
    /// without a sixteen-case switch.
    private static let parameterKeyPaths: [WritableKeyPath<VizUniforms, Float>] = [
        \.p0, \.p1, \.p2, \.p3, \.p4, \.p5, \.p6, \.p7,
        \.p8, \.p9, \.p10, \.p11, \.p12, \.p13, \.p14, \.p15,
    ]

    /// How many slots there are — one number, derived from the struct itself, that
    /// the host, the docs, and the tests all use. A visualizer has fewer options.
    static var parameterCount: Int { parameterKeyPaths.count }

    subscript(parameter index: Int) -> Float {
        get { self[keyPath: Self.parameterKeyPaths[index]] }
        set { self[keyPath: Self.parameterKeyPaths[index]] = newValue }
    }

    /// Bounds-checked `subscript(parameter:)`: a descriptor that declares more
    /// options than there are slots quietly loses the extras rather than
    /// trapping in a release build.
    mutating func setParameter(_ index: Int, to value: Float) {
        guard Self.parameterKeyPaths.indices.contains(index) else { return }
        self[parameter: index] = value
    }
}

// MARK: - Plugin model
//
// Synesthia visualizers are plugins. To add one (docs/visualizers.md goes
// through it step by step):
//   1. Put its shader functions into a .metal file of its own that includes
//      Shared.h (compiled into the app's default library at build time).
//   2. Write its `VisualizerDescriptor`. If one fragment function is all there
//      is, `make` returns `FullscreenShaderVisualizer.Pipelines`. Otherwise it
//      returns pipelines of your own, which `prepare` a class of your own.
//   3. Give the descriptor a line in VisualizerRegistry.swift, or call
//      `VisualizerRegistry.shared.register(_:)` at startup (e.g. from a loaded
//      bundle).
// Options declared in the descriptor automatically appear in the Options UI, and
// each arrives in the shader's `p` array at the slot it names.

/// One user-tunable control: `range` bounds it, `defaultValue` is where reset
/// puts it, and it lands in the slot of the shader's `p` array that it names. A
/// visualizer has at most eight, which is as many as anybody looks through. A plugin
/// loaded at runtime can have one for each slot (`VizUniforms.parameterCount`).
///
/// A toggle is not a separate kind of thing — it is an option whose value is
/// 0 or 1, drawn as a switch instead of a slider. Storing it as a `Double`
/// like every other option means persistence, reset, and the parameter mapping
/// need no special case; the shader tests it with `> 0.5`. A choice is the same
/// idea with more than two answers: the value is the index of the chosen name,
/// drawn as a pop-up menu, and the shader rounds it back to an int.
struct VisualizerOption: Identifiable {
    /// How the options popover draws the control.
    enum Kind {
        case slider
        case toggle
        /// The names to pick from; the option's value is an index into them.
        case choice([String])
    }

    let id: String
    let name: String
    let range: ClosedRange<Double>
    let defaultValue: Double
    let kind: Kind
    /// Which of the shader's `p[16]` slots this option lands in.
    ///
    /// **Declared, not inferred from array position.** The shader names the
    /// same number in its own `constant int k…` table and nothing else connects
    /// the two, so reordering this array — the natural thing to do to move a
    /// slider up the popover — used to remap every shader constant for that
    /// visualizer silently, with no build error and no test failure.
    ///
    /// Deliberately has no default: a `slot: Int = 0` would let a new option
    /// collide with an existing one just as quietly.
    let slot: Int

    init(
        id: String, name: String, range: ClosedRange<Double>, defaultValue: Double,
        kind: Kind = .slider, slot: Int
    ) {
        self.id = id
        self.name = name
        self.range = range
        self.defaultValue = defaultValue
        self.kind = kind
        self.slot = slot
    }

    /// An on/off option, stored as 0 or 1.
    static func toggle(id: String, name: String, defaultOn: Bool, slot: Int) -> VisualizerOption {
        VisualizerOption(
            id: id, name: name, range: 0...1, defaultValue: defaultOn ? 1 : 0, kind: .toggle,
            slot: slot)
    }

    /// A pick from a list of names, stored as the index of the chosen one.
    ///
    /// Tunings persist that index, so `choices` is append-only once it ships:
    /// inserting or reordering changes what a stored value means.
    static func choice(
        id: String, name: String, choices: [String], defaultIndex: Int = 0, slot: Int
    ) -> VisualizerOption {
        VisualizerOption(
            id: id, name: name, range: 0...Double(max(choices.count - 1, 0)),
            defaultValue: Double(defaultIndex), kind: .choice(choices), slot: slot)
    }
}

/// Static description of a visualizer: identity, UI strings, colors, options, and a
/// factory closure. Descriptors are cheap values that exist even when their
/// visualizer isn't instantiated. A visualizer is built in two steps when it is
/// selected, and `make` is the first of them. The first alone also runs once after
/// launch, to fill macOS's shader cache (see `VisualizerWorkshop`).
struct VisualizerDescriptor: Identifiable {
    let id: String
    let name: String
    let tagline: String
    /// The index of the palette it starts with, until somebody picks another.
    let palette: Int
    /// The colors it was designed with, in the order of the gradient on the swatch of the
    /// palette Own. One that has none doesn't offer that palette. A shader has colors of
    /// its own that it passes to `tint`: these should look like them, and nothing checks
    /// that. What only has `cosPalette` runs through four of these (`ownPalette`), and
    /// Swift code that draws in the visualizer's colors takes them from here.
    let ownColors: [SIMD3<Float>]
    /// How much has to be going on in the music for this one, 0 to 1. The Director chooses
    /// by this and the next two.
    let energy: ClosedRange<Double>
    /// Whether most of its picture is lit. Two of those shouldn't follow one another.
    let isBright: Bool
    /// The month that it is meant for, 1 to 12, or nil. In all others only somebody who
    /// picks it gets to see it.
    let month: Int?
    let options: [VisualizerOption]
    /// Compiles the visualizer's shaders: (GPU device, compiled shader library,
    /// pixel format of the view it will draw into) → its pipelines, which can
    /// `prepare` the visualizer itself.
    let make: Make
    typealias Make = @Sendable (MTLDevice, MTLLibrary, MTLPixelFormat) throws -> any VisualizerPipelines

    /// Written out rather than synthesized so the option cap is checked at
    /// the one place descriptors are built. The host silently drops options
    /// past the last slot (see `VizUniforms.setParameter`), which is the right
    /// behavior for a plugin loaded at runtime but a bug worth catching in a
    /// built-in.
    init(
        id: String, name: String, tagline: String, palette: Int = Palettes.prism,
        ownColors: [SIMD3<Float>] = [], energy: ClosedRange<Double>, isBright: Bool,
        month: Int? = nil, options: [VisualizerOption], make: @escaping Make
    ) {
        assert(
            Palettes.names.indices.contains(palette) && palette != Palettes.cover,
            "\(id) starts with a palette that isn't always there")
        assert(
            palette != Palettes.own || !ownColors.isEmpty,
            "\(id) starts with its own colors and names none")
        assert(
            options.count <= VizUniforms.parameterCount,
            "\(id) declares \(options.count) options; only \(VizUniforms.parameterCount) reach the shader")
        assert(
            options.allSatisfy { (0..<VizUniforms.parameterCount).contains($0.slot) },
            "\(id) declares an option outside the \(VizUniforms.parameterCount) shader slots")
        // Two options in one slot is silent data loss: the second write wins
        // and the first control does nothing.
        assert(
            Set(options.map(\.slot)).count == options.count,
            "\(id) declares two options in the same shader slot")
        self.id = id
        self.name = name
        self.tagline = tagline
        self.palette = palette
        self.ownColors = ownColors
        self.energy = energy
        self.isBright = isBright
        self.month = month
        self.options = options
        self.make = make
    }

    /// The palettes that somebody can pick for this one, by index.
    func palettes(hasCovers: Bool = Palettes.hasCovers) -> [Int] {
        Palettes.names.indices.filter {
            ($0 != Palettes.own || !ownColors.isEmpty) && ($0 != Palettes.cover || hasCovers)
        }
    }

    /// The ones to choose from while this is the cover and that palette is picked. A build that asks no Player for
    /// covers can still have a file open that brings one.
    func palettes(hasCovers: Bool = Palettes.hasCovers, cover: CoverColors?, picked: Int) -> [Int] {
        palettes(hasCovers: hasCovers || cover != nil || picked == Palettes.cover)
    }

    /// The palette to draw with when `stored` is the one that was picked. Where there is
    /// no cover, or this build never has one, that is the visualizer's default. So no
    /// shader has to ask.
    func palette(for stored: Int, cover: CoverColors?) -> Int {
        palettes(hasCovers: cover != nil).contains(stored) ? stored : palette
    }

    /// The same with its colors, for a swatch or the artwork tile.
    func swatch(for stored: Int, cover: CoverColors?) -> PaletteSwatch {
        PaletteSwatch(palette: palette(for: stored, cover: cover), own: ownColors, cover: cover)
    }

    /// What `cosPalette` runs through where Own is picked, for all that has no color of its
    /// own to hand to `tint`: four places of the swatch, a quarter apart.
    var ownPalette: CoverColors {
        let swatch = PaletteSwatch(palette: Palettes.own, own: ownColors)
        return CoverColors(swatch.rgb(0), swatch.rgb(0.25), swatch.rgb(0.5), swatch.rgb(0.75))
    }
}

/// What a visualizer's shaders come to on this GPU. Building a visualizer takes two
/// steps, and this is what the first one leaves behind.
///
/// 1. **`init` makes pipelines and nothing else.** No texture, no buffer, no state:
///    after launch that happens for every visualizer there is, only to have their
///    shaders compiled, and what comes of it is thrown away.
/// 2. **`prepare` makes the visualizer**, with whatever has a size or a state.
///
/// Both run off the main thread (see `VisualizerWorkshop`), because the first can
/// take half a second and the second may fill tens of megabytes. So the type is
/// `nonisolated`, and so is the `init` of the visualizer that `prepare` calls.
nonisolated protocol VisualizerPipelines: Sendable {
    /// `width` and `height` are the canvas in pixels, as it is now. They are here so
    /// that the first frame finds its textures made and doesn't allocate them on the
    /// main thread. The canvas changes its size with the window and with Render Scale,
    /// so `draw` still goes by the size of its target in every frame.
    func prepare(device: MTLDevice, width: Int, height: Int) throws -> any Visualizer
}

/// All that a visualizer gets for one frame.
struct VisualizerFrame {
    /// What the last pass draws into: the screen's drawable, or a texture during a
    /// crossfade and for the few seconds before the Director brings the next one on, when
    /// that one draws along and nobody sees it. Two visualizers draw in the same frame
    /// then, in the same command buffer.
    let target: FrameTarget
    let commandBuffer: MTLCommandBuffer
    /// The music, the clock and the user's settings, ready for the shaders.
    let uniforms: VizUniforms
    /// The full 64-band array and the waveform, for whoever wants more than the scalar
    /// features. Its `beat` is the raw one, which the uniforms have as `kick`.
    let snapshot: AudioSnapshot
    /// The last 32 beats of the spectrum, the waveform at its full length, and both of its channels.
    let music: MusicTextures
}

/// The whole runtime contract: once per frame, encode your drawing into the frame's
/// command buffer, and let its last pass draw into the frame's target.
protocol Visualizer: AnyObject, Sendable {
    func draw(_ frame: VisualizerFrame)
}

// MARK: - Settings

/// Everything the user can tune about one visualizer. Nothing here is shared
/// with any other visualizer — switching visualizers restores its own look.
struct VisualizerTuning: Codable, Equatable {
    /// How far the options let anybody move these two.
    static let sensitivities = 0.2...3.0
    static let speeds = 0.2...3.0

    var sensitivity: Double = 1.0
    var speed: Double = 1.0
    var paletteIndex: Int = 0
    /// Descriptor option values keyed by option id; missing means "default".
    var options: [String: Double] = [:]

    /// What the shader and the options popover both read. A choice is clamped
    /// to the names this version has: a tuning stored by a newer one can hold
    /// an index past the end, and clamping it anywhere further along would let
    /// the menu name one choice while the shader drew another.
    func value(for option: VisualizerOption) -> Double {
        let value = options[option.id] ?? option.defaultValue
        guard case .choice = option.kind else { return value }
        return min(max(value, option.range.lowerBound), option.range.upperBound).rounded()
    }

    static func defaults(for descriptor: VisualizerDescriptor) -> VisualizerTuning {
        var tuning = VisualizerTuning(paletteIndex: descriptor.palette)
        for option in descriptor.options {
            tuning.options[option.id] = option.defaultValue
        }
        return tuning
    }

    /// The stored palette, unless this visualizer doesn't offer it. What the options show as picked.
    func palette(for descriptor: VisualizerDescriptor) -> Int {
        descriptor.palettes(hasCovers: true).contains(paletteIndex) ? paletteIndex : descriptor.palette
    }

    /// Fills in unset options so a stored tuning can be compared to `defaults`.
    func normalized(for descriptor: VisualizerDescriptor) -> VisualizerTuning {
        var tuning = self
        tuning.paletteIndex = palette(for: descriptor)
        tuning.options = descriptor.options.reduce(into: [:]) { $0[$1.id] = value(for: $1) }
        return tuning
    }
}

/// Persisted per-visualizer tuning, keyed by visualizer id. Stored as JSON in
/// `UserDefaults` and saved on every mutation (the payload is tiny).
@Observable
final class VisualizerSettings {
    private var tunings: [String: VisualizerTuning] {
        didSet { save() }
    }

    private let defaults: UserDefaults

    private static let storageKey = "VisualizerTunings"
    private static let legacyKey = "VisualizerSettings"

    /// The store is a parameter so tests can hand in a throwaway suite. The app
    /// always passes `.standard`, and that default is what keeps the
    /// screenshots pipeline working: it injects state through the argument
    /// domain (`open -a … --args -visualizerID nebula`), and `NSArgumentDomain`
    /// exists only on `.standard`. Don't move the app onto a named suite.
    ///
    /// Up to 1.4 the first palette was stored along with every slider that somebody moved, and by Reset. So it says
    /// nothing about what they like, and the first launch of 2.0, `isFirstLaunch`, puts the one in its place that the
    /// visualizer starts with now. Any other was picked and stays, and so does the first one from then on.
    init(
        defaults: UserDefaults = .standard, registry: VisualizerRegistry = .shared,
        isFirstLaunch: Bool = false
    ) {
        self.defaults = defaults
        var stored =
            defaults.data(forKey: Self.storageKey).flatMap {
                try? JSONDecoder().decode([String: VisualizerTuning].self, from: $0)
            } ?? Self.migratedLegacyTunings(from: defaults, registry: registry)
        let isTakenOver = isFirstLaunch && !stored.isEmpty
        if isTakenOver {
            for descriptor in registry.all where stored[descriptor.id]?.paletteIndex == 0 {
                stored[descriptor.id]?.paletteIndex = descriptor.palette
            }
        }
        tunings = stored
        // The next launch isn't the first any more.
        if isTakenOver { save() }
    }

    /// What the user has set, or what the descriptor says as long as that is nothing.
    func tuning(for descriptor: VisualizerDescriptor) -> VisualizerTuning {
        tunings[descriptor.id] ?? VisualizerTuning(paletteIndex: descriptor.palette)
    }

    func update(_ descriptor: VisualizerDescriptor, _ change: (inout VisualizerTuning) -> Void) {
        var tuning = tuning(for: descriptor)
        change(&tuning)
        tunings[descriptor.id] = tuning
    }

    /// Two-way binding into one field of a visualizer's tuning, so SwiftUI
    /// sliders can edit the stored value directly.
    func binding<V>(
        _ descriptor: VisualizerDescriptor,
        _ keyPath: WritableKeyPath<VisualizerTuning, V>
    ) -> Binding<V> {
        Binding(
            get: { self.tuning(for: descriptor)[keyPath: keyPath] },
            set: { value in self.update(descriptor) { $0[keyPath: keyPath] = value } })
    }

    /// The palette, as one of those on offer: a `Picker` with no matching tag draws blank.
    func paletteBinding(_ descriptor: VisualizerDescriptor) -> Binding<Int> {
        Binding(
            get: { self.tuning(for: descriptor).palette(for: descriptor) },
            set: { value in self.update(descriptor) { $0.paletteIndex = value } })
    }

    func binding(_ descriptor: VisualizerDescriptor, option: VisualizerOption) -> Binding<Double> {
        Binding(
            get: { self.tuning(for: descriptor).value(for: option) },
            set: { value in self.update(descriptor) { $0.options[option.id] = value } })
    }

    /// The same binding as a `Bool`, for options drawn as a switch.
    func binding(_ descriptor: VisualizerDescriptor, toggle option: VisualizerOption) -> Binding<Bool> {
        Binding(
            get: { self.tuning(for: descriptor).value(for: option) > 0.5 },
            set: { value in self.update(descriptor) { $0.options[option.id] = value ? 1 : 0 } })
    }

    /// The same binding as an index, for options drawn as a menu.
    /// `value(for:)` has already clamped it to a real choice, which matters
    /// here because a `Picker` with no matching tag draws blank.
    func binding(_ descriptor: VisualizerDescriptor, choice option: VisualizerOption) -> Binding<Int> {
        Binding(
            get: { Int(self.tuning(for: descriptor).value(for: option)) },
            set: { value in self.update(descriptor) { $0.options[option.id] = Double(value) } })
    }

    func reset(_ descriptor: VisualizerDescriptor) {
        tunings[descriptor.id] = .defaults(for: descriptor)
    }

    func isDefault(_ descriptor: VisualizerDescriptor) -> Bool {
        tuning(for: descriptor).normalized(for: descriptor) == .defaults(for: descriptor)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(tunings) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }

    /// Carries the old global sensitivity/speed/palette onto every visualizer so
    /// an upgrade doesn't silently reset the user's look.
    ///
    /// FIXME: this iterates the registry once, at construction time, so a
    /// visualizer added later through `VisualizerRegistry.shared.register` never
    /// receives the carry-over. Harmless while everything registers up front;
    /// the fix is to migrate lazily in `tuning(for:)`, which is a behavior
    /// change and belongs with the external-plugin roadmap item.
    private static func migratedLegacyTunings(
        from defaults: UserDefaults, registry: VisualizerRegistry
    ) -> [String: VisualizerTuning] {
        guard let stored = defaults.dictionary(forKey: legacyKey) else { return [:] }
        let legacyOptions = stored["options"] as? [String: Double] ?? [:]
        var result: [String: VisualizerTuning] = [:]
        for descriptor in registry.all {
            var tuning = VisualizerTuning(
                sensitivity: stored["sensitivity"] as? Double ?? 1.0,
                speed: stored["speed"] as? Double ?? 1.0,
                paletteIndex: stored["paletteIndex"] as? Int ?? descriptor.palette)
            for option in descriptor.options {
                // Legacy option keys were already namespaced by visualizer.
                if let value = legacyOptions["\(descriptor.id).\(option.id)"] {
                    tuning.options[option.id] = value
                }
            }
            result[descriptor.id] = tuning
        }
        return result
    }
}

// MARK: - Pipeline helpers

/// Whether a visualizer may begin with another picture each time, one of several that were all looked at and
/// measured. The canvas of the app turns this on. Tests and `make visualizers` compare pictures, so there it is always
/// the first one.
nonisolated enum Dealing {
    static let isOn = Atomic(false)
}

/// What building a visualizer can fail with. Every case names the thing that
/// was missing, because the canvas just keeps the old visualizer and the
/// message in the log is all there is to go on.
nonisolated enum VisualizerError: LocalizedError {
    /// No such function in the shader library — almost always a typo in a
    /// function name, or a `.metal` file that didn't make it into the target.
    case missingFunction(String)
    /// The GPU refused an allocation (a buffer or texture).
    case allocationFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingFunction(let name):
            return "Shader function “\(name)” is not in the Metal library"
        case .allocationFailed(let what):
            return "Could not allocate \(what)"
        }
    }
}

/// How the color a fragment function returns (the *source*) is combined with
/// the one already in the framebuffer (the *destination*): each is multiplied
/// by its factor, and the two are added up. Alpha goes by the same factors.
nonisolated struct Blend {
    var source: MTLBlendFactor
    var destination: MTLBlendFactor

    /// Overlapping translucent things accumulate brightness the way overlapping
    /// lights do. That's the standard look for glowing particles.
    static let additive = Blend(source: .one, destination: .one)
}

/// Builds a Metal render pipeline state: the pre-validated, GPU-compiled
/// combination of one vertex function + one fragment function + output
/// format. Creating these is expensive, so visualizers build theirs once, in the
/// first of their two steps (see `VisualizerPipelines`), and reuse them every frame.
///
/// Without a `blend`, a drawn fragment replaces what was there. That is the
/// cheaper of the two by more than the arithmetic: an Apple GPU never shades
/// what something opaque will hide.
nonisolated func makeRenderPipeline(
    device: MTLDevice,
    library: MTLLibrary,
    vertex: String,
    fragment: String,
    pixelFormat: MTLPixelFormat,
    blend: Blend? = nil
) throws -> MTLRenderPipelineState {
    try makeRenderPipeline(
        device: device, library: library, vertex: vertex, fragment: fragment,
        pixelFormats: [pixelFormat], blend: blend)
}

/// The same for a fragment function that writes several targets at once
/// (`[[color(0)]]`, `[[color(1)]]`, …), in attachment order, and for a pass that has depths
/// or several samples per pixel. Every pipeline of such a pass has to say so.
nonisolated func makeRenderPipeline(
    device: MTLDevice,
    library: MTLLibrary,
    vertex: String,
    fragment: String,
    pixelFormats: [MTLPixelFormat],
    depthFormat: MTLPixelFormat = .invalid,
    samples: Int = 1,
    blend: Blend? = nil
) throws -> MTLRenderPipelineState {
    guard let vertexFunction = library.makeFunction(name: vertex) else {
        throw VisualizerError.missingFunction(vertex)
    }
    guard let fragmentFunction = library.makeFunction(name: fragment) else {
        throw VisualizerError.missingFunction(fragment)
    }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.label = fragment
    descriptor.vertexFunction = vertexFunction
    descriptor.fragmentFunction = fragmentFunction
    descriptor.depthAttachmentPixelFormat = depthFormat
    descriptor.rasterSampleCount = samples
    for (index, format) in pixelFormats.enumerated() {
        let attachment = descriptor.colorAttachments[index]!
        attachment.pixelFormat = format
        guard let blend else { continue }
        attachment.isBlendingEnabled = true
        attachment.sourceRGBBlendFactor = blend.source
        attachment.destinationRGBBlendFactor = blend.destination
        attachment.sourceAlphaBlendFactor = blend.source
        attachment.destinationAlphaBlendFactor = blend.destination
    }
    return try device.makeRenderPipelineState(descriptor: descriptor)
}

/// Builds a Metal *compute* pipeline state: one kernel function, compiled and
/// validated up front exactly like a render pipeline.
///
/// A compute pass has no triangles and no pixels — it just runs a function
/// over a grid of threads, which is what makes it the right tool for
/// simulation: 100k particles are 100k independent threads reading and writing
/// GPU memory, with no drawing involved. See `GPUParticleSystem` for the
/// dispatch and buffer plumbing built on top of this.
nonisolated func makeComputePipeline(
    device: MTLDevice,
    library: MTLLibrary,
    function: String
) throws -> MTLComputePipelineState {
    guard let kernel = library.makeFunction(name: function) else {
        throw VisualizerError.missingFunction(function)
    }
    return try device.makeComputePipelineState(function: kernel)
}
