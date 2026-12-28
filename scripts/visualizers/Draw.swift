import Foundation

/// Frames for somebody else to make something of, such as the pictures of the site (`web/scripts/pictures.mjs`).
/// It measures nothing.
///
///     visualizers --list             the visualizers and what the app says about them, as JSON
///     visualizers --draw '<JSON>'    a `Request`, whose frames go to the standard output as BGRA bytes, from the
///                                    top left and one after another
enum Draw {
    /// One visualizer, a piece of a song, and what a user has changed.
    private struct Request: Decodable {
        let visualizer: String
        /// One of `SynesthiaTests/Songs`, or "demo" for the Demo Track.
        let song: String
        /// Seconds into the song, for the first frame.
        let at: Double
        /// How long. Without it, it is the one frame.
        var seconds: Double?
        /// Frames a second that are wanted, of the 60 that are drawn.
        var rate: Int?
        let width: Int
        let height: Int
        /// The name of a Palette.
        var palette: String?
        var options: [String: Double]?
        /// Seconds that are drawn before the first frame.
        var warmUp: Double?
    }

    static func list() throws {
        struct Entry: Encodable {
            let id: String
            let name: String
            let tagline: String
            let palette: String
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let entries = VisualizerRegistry.shared.all.map {
            Entry(id: $0.id, name: $0.name, tagline: $0.tagline, palette: Palettes.names[$0.palette])
        }
        Voice.say(String(decoding: try encoder.encode(entries), as: UTF8.self))
    }

    static func frames(_ json: String) throws {
        let request = try JSONDecoder().decode(Request.self, from: Data(json.utf8))
        guard let descriptor = VisualizerRegistry.shared.descriptor(id: request.visualizer) else {
            throw Complaint("There is no visualizer called \(request.visualizer).")
        }
        let every = 60 / (request.rate ?? 60)
        guard every * (request.rate ?? 60) == 60 else {
            throw Complaint("60 frames a second can't be \(request.rate ?? 0) without some of them twice.")
        }
        let stage = try Stage(descriptor, request.width, request.height, studio: Studio())
        stage.cover = Shot.cover
        if let palette = request.palette {
            guard let index = Palettes.names.firstIndex(of: palette) else {
                throw Complaint("There is no Palette called \(palette).")
            }
            stage.tuning.paletteIndex = index
        }
        for (id, value) in request.options ?? [:] {
            guard descriptor.options.contains(where: { $0.id == id }) else {
                throw Complaint("\(descriptor.name) has no Option called \(id).")
            }
            stage.tuning.options[id] = value
        }

        // The Demo Track comes with its map, so it is a song that the app knows. The others play for the first time.
        let song = try TestSong(request.song)
        let timeline = try song.timeline(request.song == "demo" ? .map : .clock)
        let frame = 1.0 / 60
        let first = max(request.at - (request.warmUp ?? 6), 0)
        let last = request.at + (request.seconds ?? frame)
        var count = 0
        let output = FileHandle.standardOutput
        try stage.play(song.hearing(), timeline, from: first, to: last) { time in
            guard time > request.at - frame / 2 else { return }
            if count.isMultiple(of: every) { try output.write(contentsOf: Data(try stage.picture())) }
            count += 1
        }
    }
}
