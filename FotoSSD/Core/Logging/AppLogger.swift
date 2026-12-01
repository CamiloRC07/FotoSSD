import Foundation
import os

/// Severity of a log entry. Ordered from least to most severe.
enum LogLevel: Int, Comparable, Sendable, CaseIterable {
    case debug
    case info
    case warning
    case error

    /// Fixed-width label used in the log file.
    var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO "
        case .warning: return "WARN "
        case .error: return "ERROR"
        }
    }

    static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Log categories (spec §14).
enum LogCategory: String, Sendable, CaseIterable {
    case engine
    case photos
    case destination
    case db
    case bg
    case ui
}

/// Writes every entry to os.Logger and to the app's own rotating log file (spec §14).
///
/// Never log photo contents or location data.
struct AppLogger: Sendable {
    static let subsystem = Bundle.main.bundleIdentifier ?? "cl.fotossd.app"

    let category: LogCategory
    private let osLogger: Logger
    private let sink: FileLogSink?

    init(category: LogCategory, sink: FileLogSink? = FileLogSink.shared) {
        self.category = category
        self.osLogger = Logger(subsystem: AppLogger.subsystem, category: category.rawValue)
        self.sink = sink
    }

    func debug(_ message: String) { log(.debug, message) }
    func info(_ message: String) { log(.info, message) }
    func warning(_ message: String) { log(.warning, message) }
    func error(_ message: String) { log(.error, message) }

    func log(_ level: LogLevel, _ message: String) {
        switch level {
        case .debug: osLogger.debug("\(message, privacy: .public)")
        case .info: osLogger.info("\(message, privacy: .public)")
        case .warning: osLogger.warning("\(message, privacy: .public)")
        case .error: osLogger.error("\(message, privacy: .public)")
        }
        sink?.write(level: level, category: category, message: message)
    }
}

/// App-wide loggers, one per category.
enum Log {
    static let engine = AppLogger(category: .engine)
    static let photos = AppLogger(category: .photos)
    static let destination = AppLogger(category: .destination)
    static let db = AppLogger(category: .db)
    static let bg = AppLogger(category: .bg)
    static let ui = AppLogger(category: .ui)
}
