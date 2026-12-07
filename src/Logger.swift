import Darwin
import Foundation
import os

public final class Logger {
    public static let shared = Logger()

    public static var defaultLogFilePath: String {
        if let override = ProcessInfo.processInfo.environment["FLICKD_LOG_PATH"], !override.isEmpty {
            return override
        }
        return (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/flickd.log")
    }

    public static let defaultMaxBytes: UInt64 = 2 * 1024 * 1024

    public let logFilePath: String
    private let maxBytes: UInt64
    private let formatter: ISO8601DateFormatter
    private var lock = os_unfair_lock()
    private var _debugMode: Bool = false

    public var debugMode: Bool {
        get {
            os_unfair_lock_lock(&lock)
            defer { os_unfair_lock_unlock(&lock) }
            return _debugMode
        }
        set {
            os_unfair_lock_lock(&lock)
            _debugMode = newValue
            os_unfair_lock_unlock(&lock)
        }
    }

    public init(logFilePath: String = Logger.defaultLogFilePath, maxBytes: UInt64 = Logger.defaultMaxBytes) {
        self.logFilePath = logFilePath
        self.maxBytes = max(1024, maxBytes)
        self.formatter = ISO8601DateFormatter()
    }

    public func ensureLogFileExists() {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        ensureLogFileLocked()
    }

    public func info(_ msg: String) {
        writeLine(msg)
    }

    public func debug(_ msg: String) {
        os_unfair_lock_lock(&lock)
        let enabled = _debugMode
        os_unfair_lock_unlock(&lock)
        guard enabled else { return }
        writeLine("DEBUG: \(msg)")
    }

    public func error(_ msg: String) {
        writeLine("ERROR: \(msg)")
    }

    private func ensureLogFileLocked() {
        let dir = (logFilePath as NSString).deletingLastPathComponent
        if !dir.isEmpty && !FileManager.default.fileExists(atPath: dir) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }
        if !FileManager.default.fileExists(atPath: logFilePath) {
            let fd = Darwin.open(logFilePath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
            if fd >= 0 {
                Darwin.close(fd)
            }
        }
    }

    private func writeLine(_ msg: String) {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [flickd] \(msg)\n"

        fputs(line, stderr)
        fflush(stderr)

        // Avoid duplicate writes if stderr is already redirected to logFilePath.
        if isStderrRedirectedToLogFileLocked() {
            return
        }

        ensureLogFileLocked()
        rotateIfNeededLocked()

        let fd = Darwin.open(logFilePath, O_WRONLY | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }

        line.withCString { cStr in
            let len = strlen(cStr)
            var offset = 0
            while offset < len {
                let written = Darwin.write(fd, cStr + offset, len - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }

    private func statLogFileLocked(_ outStat: inout Darwin.stat) -> Bool {
        let fd = Darwin.open(logFilePath, O_RDONLY)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return Darwin.fstat(fd, &outStat) == 0
    }

    private func isStderrRedirectedToLogFileLocked() -> Bool {
        var errStat = Darwin.stat()
        var fileStat = Darwin.stat()
        guard Darwin.fstat(STDERR_FILENO, &errStat) == 0,
              statLogFileLocked(&fileStat) else {
            return false
        }
        return errStat.st_dev == fileStat.st_dev && errStat.st_ino == fileStat.st_ino
    }

    private func rotateIfNeededLocked() {
        var fileStat = Darwin.stat()
        guard statLogFileLocked(&fileStat) else { return }
        guard UInt64(max(0, fileStat.st_size)) > maxBytes else { return }

        let rotatedPath = logFilePath + ".1"
        _ = Darwin.unlink(rotatedPath)
        _ = Darwin.rename(logFilePath, rotatedPath)
    }
}

public var debugMode: Bool {
    get { Logger.shared.debugMode }
    set { Logger.shared.debugMode = newValue }
}

public func logInfo(_ msg: String) {
    Logger.shared.info(msg)
}

public func logDebug(_ msg: String) {
    Logger.shared.debug(msg)
}

public func logError(_ msg: String) {
    Logger.shared.error(msg)
}
