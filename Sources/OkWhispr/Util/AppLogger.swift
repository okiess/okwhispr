import Foundation

/// A tiny file logger so a menu-bar app (no stdout) can be inspected.
/// Writes to ~/Library/Logs/OkWhispr.log. At 1 MB the file is moved to
/// OkWhispr.old.log, so at most two files exist.
///
/// Never log transcripts or which keys were pressed.
enum AppLogger {
    static let logURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/OkWhispr.log")
    private static let oldLogURL = logURL.deletingPathExtension().appendingPathExtension("old.log")
    private static let maximumBytes: UInt64 = 1_000_000

    private static let queue = DispatchQueue(label: "com.inceedo.okwhispr.log")
    /// Only used on `queue`.
    private static let formatter = ISO8601DateFormatter()

    static func log(_ message: String) {
        let date = Date()
        queue.async { write("\(formatter.string(from: date))  \(message)\n") }
    }

    static func error(_ message: String) {
        log("ERROR \(message)")
    }

    /// The file is opened for every line, because a self-test can write to it at
    /// the same time. O_APPEND keeps the lines of both processes intact.
    private static func write(_ line: String) {
        let descriptor = open(logURL.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { return }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try? handle.write(contentsOf: Data(line.utf8))
        if let size = try? handle.seekToEnd(), size > maximumBytes {
            try? FileManager.default.removeItem(at: oldLogURL)
            try? FileManager.default.moveItem(at: logURL, to: oldLogURL)
        }
    }
}
