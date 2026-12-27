import AppKit
import Metal
import SwiftUI
import Testing

@testable import Synesthia

/// Tests for the list of visualizers: that every one of them is complete, and that
/// there can be more than nine.
@MainActor
struct VisualizerRegistryTests {

    // MARK: - The app's own

    /// What the gallery and the Options panel need of each. Eight Options are as many
    /// as anybody looks through. Nebula had ten before there was a limit, and people
    /// have tuned them.
    @Test func everyVisualizerIsComplete() throws {
        var seen = Set<String>()
        for descriptor in VisualizerRegistry.shared.all {
            let id = descriptor.id
            #expect(seen.insert(id).inserted, "two are called \(id)")
            #expect(!descriptor.name.isEmpty, "\(id)")
            #expect(!descriptor.tagline.isEmpty, "\(id)")
            #expect(descriptor.options.count <= (id == "nebula" ? 10 : 8), "\(id) has too many Options")
            #expect(Set(descriptor.options.map(\.id)).count == descriptor.options.count, "\(id)")
            for option in descriptor.options {
                #expect(
                    option.range.contains(option.defaultValue),
                    "\(id).\(option.id) defaults outside its range")
            }
            // What the automatic switch is to choose by, and a palette that is there whatever is playing.
            #expect(descriptor.energy.lowerBound >= 0 && descriptor.energy.upperBound <= 1, "\(id)")
            #expect(descriptor.energy.upperBound - descriptor.energy.lowerBound >= 0.3, "\(id) suits nothing")
            #expect(descriptor.palettes(hasCovers: false).contains(descriptor.palette), "\(id)")

            let url = Bundle.main.url(forResource: id, withExtension: "jpg")
            let thumbnail = url.flatMap { NSImageRep(contentsOf: $0) }
            #expect(
                thumbnail?.pixelsWide == 640 && thumbnail?.pixelsHigh == 400,
                "\(id) has no thumbnail; see `make visualizers ARGS=--help`")
        }
        #expect(!seen.isEmpty)
    }

    // MARK: - One with 22

    private static func madeUp(_ id: String) -> VisualizerDescriptor {
        VisualizerDescriptor(id: id, name: id, tagline: "", energy: 0...1, isBright: false, options: []) {
            try FullscreenShaderVisualizer.Pipelines(fragment: "", device: $0, library: $1, pixelFormat: $2)
        }
    }

    private let many = VisualizerRegistry((1...22).map { madeUp("made-up-\($0)") })

    @Test func aRegistryOf22HasNineShortcuts() {
        #expect(Set(many.all.map(\.id)).count == 22)
        #expect(many.all.map { many.descriptor(id: $0.id)?.name } == many.all.map(\.name))

        let shortcuts = many.all.map { many.shortcut(for: $0.id) }
        #expect(
            shortcuts.prefix(9).map { $0?.key.character } == ["1", "2", "3", "4", "5", "6", "7", "8", "9"])
        #expect(shortcuts.prefix(9).allSatisfy { $0?.modifiers == .command })
        #expect(shortcuts.dropFirst(9).count == 13)
        #expect(shortcuts.dropFirst(9).allSatisfy { $0 == nil })
        #expect(many.shortcut(for: "retired") == nil)
    }

    /// Tunings are stored by id, so an id that is taken stays with whoever had it.
    @Test func registeringATakenIDChangesNothing() {
        var registry = many
        registry.register(
            VisualizerDescriptor(
                id: "made-up-3", name: "Another", tagline: "", energy: 0...1, isBright: false, options: [],
                make: many.all[0].make))
        #expect(registry.all.count == 22)
        #expect(registry.descriptor(id: "made-up-3")?.name == "made-up-3")
        registry.register(Self.madeUp("made-up-23"))
        #expect(registry.all.last?.id == "made-up-23")
    }
}
