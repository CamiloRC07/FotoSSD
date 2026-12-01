import Foundation
import os

/// Appends log lines to `<directory>/<baseName>.log`, rotating to `.1.log`, `.2.log`…
/// (spec §14: 3 files × 5 MB in Documents/logs/, visible in Files → On My iPhone → FotoSSD).
///
/// Line format: `<ISO 8601 timestamp> <LEVEL> [<category>] <message>`.
/// All file work happens on a private serial queue; `write` never blocks the caller.
final class FileLogSink: @unchecked Sendable {
    /// The app's log sink in Documents/logs/. Nil only if Documents cannot be located.
    static let shared: FileLogSink? = {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return nil
        }
        return FileLogSink(directory: documents.appendingPathComponent("logs", isDirectory: true))
    }()

    static let defaultMaxFileSize = 5 * 1024 * 1024
    static let defaultMaxFiles = 3

    let directory: URL
    let baseName: String
    let maxFileSize: Int
    let maxFiles: Int

    // Everything below is only touched on `queue`.
    private let queue = DispatchQueue(label: "cl.fotossd.logsink", qos: .utility)
    private var handle: FileHandle?
    private var currentSize = 0
    private let timestampFormatter: ISO8601DateFormatter
    private let fallbackLogger = Logger(subsystem: AppLogger.subsystem, category: "logsink")

    init(
        directory: URL,
        baseName: String = "fotossd",
        maxFileSize: Int = FileLogSink.defaultMaxFileSize,
        maxFiles: Int = FileLogSink.defaultMaxFiles
    ) {
        self.directory = directory
        self.baseName = baseName
        self.maxFileSize = max(1, maxFileSize)
        self.maxFiles = max(1, maxFiles)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        self.timestampFormatter = formatter
    }

    /// URL of the file at `index` (0 = current, 1 = previous, …).
    func fileURL(index: Int) -> URL {
        let name = index == 0 ? "\(baseName).log" : "\(baseName).\(index).log"
        return directory.appendingPathComponent(name, isDirectory: false)
    }

    func write(level: LogLevel, category: LogCategory, message: String, date: Date = Date()) {
        queue.async {
            let line = self.formatLine(level: level, category: category, message: message, date: date)
            self.append(line)
        }
    }

    /// Waits until every pending line has been written. Used by tests (and before sharing logs).
    func flush() {
        queue.sync {}
    }

    // MARK: - Queue-confined

    private func formatLine(level: LogLevel, category: LogCategory, message: String, date: Date) -> String {
        // One entry per line: escape embedded newlines.
        let flat = message
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\(timestampFormatter.string(from: date)) \(level.label) [\(category.rawValue)] \(flat)\n"
    }

    private func append(_ line: String) {
        let data = Data(line.utf8)
        do {
            try openIfNeeded()
            if currentSize > 0, currentSize + data.count > maxFileSize {
                try rotate()
                try openIfNeeded()
            }
            try handle?.write(contentsOf: data)
            currentSize += data.count
        } catch {
            fallbackLogger.error("Log file write failed: \(String(describing: error), privacy: .public)")
            try? handle?.close()
            handle = nil
        }
    }

    private func openIfNeeded() throws {
        guard handle == nil else { return }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = fileURL(index: 0)
        if !fileManager.fileExists(atPath: url.path) {
            guard fileManager.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let newHandle = try FileHandle(forWritingTo: url)
        currentSize = Int(try newHandle.seekToEnd())
        handle = newHandle
    }

    private func rotate() throws {
        try handle?.close()
        handle = nil
        currentSize = 0
        let fileManager = FileManager.default
        let oldest = fileURL(index: maxFiles - 1)
        if fileManager.fileExists(atPath: oldest.path) {
            try fileManager.removeItem(at: oldest)
        }
        guard maxFiles >= 2 else { return }
        for index in stride(from: maxFiles - 2, through: 0, by: -1) {
            let source = fileURL(index: index)
            if fileManager.fileExists(atPath: source.path) {
                try fileManager.moveItem(at: source, to: fileURL(index: index + 1))
            }
        }
    }
}
