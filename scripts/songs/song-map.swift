import Foundation
import QuartzCore
import Synchronization

// song-map [--analysis <folder>] [--map <folder>] <file>...     what the app gets to know about a song that is opened
//
// song-map.sh says more.

/// Notes what Music Understanding says on its way to the mapper.
nonisolated private final class Eavesdropper: SongAnalyst {
    typealias Answer = Result<SongAnalysis, any Error>
    let heard = Mutex<Answer?>(nil)

    func analyze(_ file: URL) async throws -> SongAnalysis {
        let answer: Answer
        do {
            answer = .success(try await MusicUnderstandingAnalyst().analyze(file))
        } catch {
            answer = .failure(error)
        }
        heard.withLock { $0 = answer }
        return try answer.get()
    }
}

@main struct SongMapTool {
    static func main() async throws {
        var (files, folders) = ([] as [URL], [:] as [String: URL])
        var arguments = CommandLine.arguments.dropFirst()
        while let argument = arguments.popFirst() {
            if ["--analysis", "--map"].contains(argument), let folder = arguments.popFirst() {
                folders[argument] = URL(filePath: folder)
            } else if argument.hasPrefix("--") {
                files = []
                break
            } else {
                files.append(URL(filePath: argument))
            }
        }
        guard !files.isEmpty else {
            print("Usage: make song-map ARGS=\"[--analysis <folder>] [--map <folder>] <file>...\"")
            exit(2)
        }
        var isGood = true
        for file in files {
            let (listener, start) = (Eavesdropper(), CACurrentMediaTime())
            let map = await SongMapper(analyst: listener).map(of: file)
            let took = CACurrentMediaTime() - start
            let (name, answer) = (
                file.deletingPathExtension().lastPathComponent, listener.heard.withLock { $0 }
            )
            if let folder = folders["--analysis"], case .success(let analysis) = answer {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                try encoder.encode(analysis).write(to: folder.appending(path: "\(name)-analysis.json"))
            }
            guard let map else {
                print("\(name): no map. \(reason(for: file, answer))")
                isGood = false
                continue
            }
            let data = try map.propertyList()
            if let folder = folders["--map"] {
                try data.write(to: folder.appending(path: "\(name).\(SongMapper.suffix)"))
            }
            describe(map, name: name, took: took, size: data.count)
        }
        exit(isGood ? 0 : 1)
    }

    /// Why there is none. The mapper doesn't say, because the app does the same about all of them.
    private static func reason(for file: URL, _ answer: Eavesdropper.Answer?) -> String {
        switch (Result { try MonoFile(file).length }, answer) {
        case (.failure(let error), _):
            "It can't be read: \(error.localizedDescription)"
        case (.success(let length), _) where length > SongMapper.longest:
            "It is longer than \(Int(SongMapper.longest / 60)) minutes."
        case (_, .failure(let error)):
            "Music Understanding refuses it: \(error.localizedDescription)"
        default:
            "There is no beat in it."
        }
    }

    static func describe(_ map: SongMap, name: String, took: Double, size: Int) {
        func clock(_ time: Double) -> String {
            String(format: "%d:%05.2f", Int(time) / 60, time.remainder(60))
        }
        let middle = Double(map.beats.count / 2)
        print(
            String(
                format: "%@: %@, %.1f BPM in the middle, %d beats, %d bars, %.1f KB, %.1f s", name,
                clock(map.length), 60 / map.period(at: middle), map.beats.count, map.bars.count,
                Double(size) / 1_000, took))
        print("  Sections  " + map.sections.map(clock).joined(separator: "  "))
        for (drop, build) in zip(map.drops, map.builds) {
            print("  Drop      \(clock(drop)), the way up to it from \(clock(build))")
        }
    }
}

extension Double {
    fileprivate func remainder(_ whole: Double) -> Double { truncatingRemainder(dividingBy: whole) }
}
