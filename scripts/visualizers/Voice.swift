import Foundation

/// Prints for whoever started this. macOS's flash detector prints addresses to the standard output, and Metal
/// has things to say on the other one, so in a process that uses them both go to `log` or nowhere.
nonisolated enum Voice {
    private static let output = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: false)
    private static let errors = FileHandle(fileDescriptor: dup(STDERR_FILENO), closeOnDealloc: false)

    static func say(_ line: String) {
        output.write(Data((line + "\n").utf8))
    }

    /// Says why this ends, also after `quietOthers`.
    static func complain(_ line: String) {
        errors.write(Data((line + "\n").utf8))
    }

    static func quietOthers(to log: URL = URL(filePath: "/dev/null")) {
        _ = (output, errors)
        let file = open(log.path, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o644)
        dup2(file, STDOUT_FILENO)
        dup2(file, STDERR_FILENO)
        close(file)
    }
}
