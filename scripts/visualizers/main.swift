import Foundation
import Synchronization

// `make visualizers`. Draws the app's visualizers from its own sources, without the app, and measures them.
// `--help` says how to use it, and docs/visualizers.md when.

let arguments = Array(CommandLine.arguments.dropFirst())
let isChild = arguments.first == "--child"
// Nebula begins with its pillars here. With NEBULA_PART=1 to 5 it is another part of its cloud.
if let part = ProcessInfo.processInfo.environment["NEBULA_PART"].flatMap(Int.init) {
    NebulaVisualizer.firstPart.store(part, ordering: .relaxed)
}
do {
    if isChild {
        try Child(arguments).run()
    } else if arguments == ["--list"] {
        try Draw.list()
    } else if arguments.count == 2, arguments[0] == "--draw" {
        try Draw.frames(arguments[1])
    } else {
        let command = try Command(arguments)
        if command.wantsHelp {
            Voice.say(Command.help)
        } else if command.checksItself {
            exit(try SelfTest.passes() ? 0 : 1)
        } else {
            let report = try Run(command).perform()
            // A visualizer that broke is an error, and a missed limit is one only for `--strict`.
            exit(!report.broken.isEmpty ? 2 : command.isStrict && !report.passed ? 1 : 0)
        }
    }
} catch {
    // What a child has to say goes into its log, and the run shows it from there.
    if isChild {
        FileHandle.standardError.write(Data("error: \(error)\n".utf8))
    } else {
        Voice.complain("error: \(error)")
    }
    exit(2)
}
