import Foundation

public enum LogLevel: String, Codable, Comparable {
    case debug = "DEBUG"
    case info = "INFO"
    case warn = "WARN"
    case error = "ERROR"

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warn: return 2
        case .error: return 3
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct LogEntry: Identifiable, Equatable {
    public let id: UUID
    public let date: Date
    public let level: LogLevel
    public let category: String
    public let message: String

    public init(date: Date = Date(), level: LogLevel, category: String, message: String) {
        self.id = UUID()
        self.date = date
        self.level = level
        self.category = category
        self.message = message
    }
}

/// 轻量线程安全日志：内存环形缓冲 + 文件追加。
public final class AppLog {
    public static let shared = AppLog()

    private let lock = NSLock()
    private var entries: [LogEntry] = []
    private var observers: [(UUID, (LogEntry) -> Void)] = []
    private let maxEntries = 3000
    private let writeQueue = DispatchQueue(label: "git-speed.log-writer", qos: .utility)
    private let formatter: DateFormatter

    private init() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        formatter = f
        AppPaths.ensureDirectories()
    }

    @discardableResult
    public func addObserver(_ handler: @escaping (LogEntry) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        observers.append((id, handler))
        lock.unlock()
        return id
    }

    public func removeObserver(_ id: UUID) {
        lock.lock()
        observers.removeAll { $0.0 == id }
        lock.unlock()
    }

    public func snapshot() -> [LogEntry] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func clear() {
        lock.lock()
        entries.removeAll()
        lock.unlock()
    }

    public func log(_ level: LogLevel, category: String, _ message: String) {
        let entry = LogEntry(level: level, category: category, message: message)
        lock.lock()
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        let observersCopy = observers
        lock.unlock()

        if Thread.isMainThread {
            observersCopy.forEach { $0.1(entry) }
        } else {
            DispatchQueue.main.async {
                observersCopy.forEach { $0.1(entry) }
            }
        }

        let line = "\(formatter.string(from: entry.date)) [\(level.rawValue)] [\(category)] \(message)\n"
        writeQueue.async {
            self.appendToFile(line)
        }
    }

    private func appendToFile(_ line: String) {
        let fm = FileManager.default
        let url = AppPaths.logFile
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64, size > 2 * 1024 * 1024 {
            let rotated = url.deletingLastPathComponent().appendingPathComponent("app.log.1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        }
    }

    public func debug(_ category: String, _ message: String) { log(.debug, category: category, message) }
    public func info(_ category: String, _ message: String) { log(.info, category: category, message) }
    public func warn(_ category: String, _ message: String) { log(.warn, category: category, message) }
    public func error(_ category: String, _ message: String) { log(.error, category: category, message) }
}
