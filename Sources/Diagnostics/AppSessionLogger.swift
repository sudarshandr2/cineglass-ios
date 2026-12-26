import Darwin
import Foundation
import OSLog

/// Persistent log categories surfaced by the in-app Debug Logs viewer.
enum LogCategory: String, CaseIterable, Sendable {
    case capture = "CAPTURE"
    case depth = "DEPTH"
    case camera = "CAMERA"
    case export = "EXPORT"
    case system = "SYSTEM"
}

/// Severity levels. `[ERROR]` and `WARN` lines are written verbatim to the log file.
enum LogLevel: String, Sendable {
    case debug = "DEBUG"
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"

    var osLogType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .warning: .default
        case .error: .error
        }
    }
}

/// Segmented scope selector in the Debug Logs sheet.
enum LogScope: String, CaseIterable, Identifiable, Sendable {
    case current = "Current"
    case previous = "Previous"
    case system = "System (OSLog)"

    var id: String { rawValue }
}

/// Filter chips in the Debug Logs sheet.
enum LogFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case capture = "Capture"
    case depth = "Depth"
    case camera = "Camera"
    case export = "Export"
    case errors = "Errors"

    var id: String { rawValue }
}

/// Thread-safe, two-session persistent file logger (Stage 9B-Fix-2C).
///
/// * `Application Support/CineGlassLogs/session-current.log` — active app run.
/// * `Application Support/CineGlassLogs/session-previous.log` — atomically rotated prior run.
/// * Every line is `[HH:mm:ss.SSS] [RAM:NNNMB] [CATEGORY] [LEVEL] message`, where `RAM` is the
///   process `phys_footprint` in MB, and is mirrored to `os.Logger(subsystem: "com.cineglass.app",
///   category: category.rawValue)`.
/// * The active file is capped at 512 KB: on rollover the environment header + most recent tail
///   are kept. Error lines and `flushImmediately` milestones synchronize the file handle so logs
///   survive force-quit / Jetsam termination.
final class AppSessionLogger: @unchecked Sendable {
    static let shared = AppSessionLogger()

    static let defaultMaxLogBytes = 512 * 1024
    static let currentFileName = "session-current.log"
    static let previousFileName = "session-previous.log"
    static let subsystem = "com.cineglass.app"
    static let headerStart = "================ CineGlass Session Log ================"
    static let headerEnd = "======================================================="

    let directory: URL
    let maxLogBytes: Int
    let currentURL: URL
    let previousURL: URL

    private let lock = NSLock()
    private let timeFormatter: DateFormatter
    private var headerText = ""
    private var headerData = Data()
    private var currentSize = 0
    private var fileHandle: FileHandle?
    private var sessionActive = false

    init(directory: URL? = nil, maxLogBytes: Int = AppSessionLogger.defaultMaxLogBytes) {
        let resolvedDirectory: URL
        if let directory {
            resolvedDirectory = directory
        } else {
            let base = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            resolvedDirectory = base.appendingPathComponent("CineGlassLogs", isDirectory: true)
        }
        self.directory = resolvedDirectory
        self.maxLogBytes = max(maxLogBytes, 1024)
        self.currentURL = resolvedDirectory.appendingPathComponent(Self.currentFileName)
        self.previousURL = resolvedDirectory.appendingPathComponent(Self.previousFileName)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        self.timeFormatter = formatter
    }

    deinit {
        if let handle = fileHandle {
            try? handle.close()
        }
    }

    // MARK: - Session lifecycle

    /// Rotates `session-current.log` → `session-previous.log` atomically and starts a fresh
    /// `session-current.log` with the structured environment header. Called once at app launch.
    func startNewSession() {
        lock.lock()
        defer { lock.unlock() }
        startNewSessionLocked()
    }

    /// Clears both stored session logs (used by the Debug Logs "Clear" action after confirmation).
    func clearStoredLogs() {
        lock.lock()
        defer { lock.unlock() }
        closeHandleLocked()
        try? FileManager.default.removeItem(at: currentURL)
        try? FileManager.default.removeItem(at: previousURL)
        sessionActive = false
        currentSize = 0
        headerText = ""
        headerData = Data()
    }

    /// Synchronizes the active log file to disk (safe to call from tests / critical points).
    func flush() {
        lock.lock()
        defer { lock.unlock() }
        try? fileHandle?.synchronize()
    }

    // MARK: - Logging

    /// Appends one structured line to `session-current.log` and mirrors it to `os.Logger`.
    func log(
        _ category: LogCategory,
        level: LogLevel = .info,
        _ message: String,
        flushImmediately: Bool = false
    ) {
        let footprintMB = Self.currentPhysFootprintMB()
        lock.lock()
        ensureSessionActiveLocked()
        let stamp = timeFormatter.string(from: Date())
        let line = "[\(stamp)] [RAM:\(String(format: "%03d", footprintMB))MB] [\(category.rawValue)] [\(level.rawValue)] \(message)\n"
        appendLocked(line, flush: level == .error || flushImmediately)
        lock.unlock()
        let trimmed = line.trimmingCharacters(in: .newlines)
        let osLogger = Logger(subsystem: Self.subsystem, category: category.rawValue)
        osLogger.log(level: level.osLogType, "\(trimmed, privacy: .public)")
    }

    // MARK: - Reading & exporting

    /// Current in-memory/latest environment header (first lines of `session-current.log`).
    func sessionHeaderText() -> String {
        lock.lock()
        defer { lock.unlock() }
        return headerText.isEmpty ? Self.makeEnvironmentHeader() : headerText
    }

    /// Raw text for one selected scope (`Current` file, `Previous` file, or `System (OSLog)`).
    func logText(scope: LogScope) -> String {
        switch scope {
        case .current:
            if let text = Self.readText(at: currentURL) {
                return text
            }
            lock.lock()
            let cachedHeader = headerText
            lock.unlock()
            return cachedHeader.isEmpty ? "No session log recorded yet.\n" : cachedHeader
        case .previous:
            return Self.readText(at: previousURL) ?? "No previous session log is stored yet.\n"
        case .system:
            return readCurrentProcessOSLogs()
        }
    }

    /// On-demand unified OS log entries for the current process (includes Apple framework /
    /// AVFoundation / CoreML / Metal notices alongside CineGlass `os.Logger` mirrors). Returns an
    /// explanatory line when `OSLogStore` is unavailable in the current environment.
    func readCurrentProcessOSLogs(limit: Int = 400) -> String {
        let cappedLimit = max(limit, 1)
        do {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let entries = try store.getEntries(at: nil, matching: nil)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "HH:mm:ss.SSS"
            var lines: [String] = []
            for entry in entries {
                let rawMessage = entry.composedMessage
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawMessage.isEmpty else { continue }
                let message = rawMessage
                    .replacingOccurrences(of: "\r\n", with: " ")
                    .replacingOccurrences(of: "\n", with: " ")
                let time = formatter.string(from: entry.date)
                let logEntry = entry as? OSLogEntryLog
                let category = (logEntry?.category.isEmpty ?? true) ? "OSLOG" : (logEntry?.category ?? "OSLOG")
                let subsystem = (logEntry?.subsystem.isEmpty ?? true) ? "-" : (logEntry?.subsystem ?? "-")
                let levelText: String
                switch logEntry?.level {
                case .some(.error), .some(.fault): levelText = "ERROR"
                case .some(.debug): levelText = "DEBUG"
                default: levelText = "INFO"
                }
                lines.append("[\(time)] [OSLOG] [\(levelText)] [\(category)] [\(subsystem)] \(message)")
                if lines.count > cappedLimit {
                    lines.removeFirst(lines.count - cappedLimit)
                }
            }
            guard !lines.isEmpty else {
                return "No OSLog entries captured for this process yet.\n"
            }
            return lines.joined(separator: "\n") + "\n"
        } catch {
            return "OSLogStore unavailable in this environment: \(error.localizedDescription)\n"
        }
    }

    /// Plain-text copy/share bundle combining the environment header with the selected log scope.
    func exportBundleText(scope: LogScope, filter: LogFilter = .all) -> String {
        let selected: String
        switch scope {
        case .current:
            selected = logText(scope: .current)
        case .previous:
            selected = logText(scope: .previous)
        case .system:
            selected = sessionHeaderText() + readCurrentProcessOSLogs()
        }
        let filtered = Self.filteredLogText(selected, filter: filter)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamp = formatter.string(from: Date())
        return "CineGlass Debug Logs\nScope: \(scope.rawValue)\nFilter: \(filter.rawValue)\nExported: \(stamp)\n\n\(filtered)"
    }

    /// Applies a filter chip to raw log text. Header lines (anything that is not a `[time] [...]`
    /// log line) are preserved so copied bundles always carry environment context.
    static func filteredLogText(_ text: String, filter: LogFilter) -> String {
        guard filter != .all else { return text }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var kept: [String] = []
        kept.reserveCapacity(lines.count)
        for line in lines {
            guard line.hasPrefix("["), line.contains("] [RAM:") || line.contains("] [OSLOG]") else {
                if !line.isEmpty || filter == .all {
                    kept.append(line)
                }
                continue
            }
            let matches: Bool
            switch filter {
            case .all:
                matches = true
            case .capture:
                matches = line.contains("] [CAPTURE] [")
            case .depth:
                matches = line.contains("] [DEPTH] [")
            case .camera:
                matches = line.contains("] [CAMERA] [")
            case .export:
                matches = line.contains("] [EXPORT] [")
            case .errors:
                matches = line.contains("] [ERROR] ")
            }
            if matches {
                kept.append(line)
            }
        }
        return kept.joined(separator: "\n")
    }

    // MARK: - Environment telemetry

    /// Current process `phys_footprint` in MB via `task_vm_info`.
    static func currentPhysFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride
        )
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(
                    mach_task_self_,
                    task_flavor_t(TASK_VM_INFO),
                    rebound,
                    &count
                )
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Int(UInt64(info.phys_footprint) / 1_000_000)
    }

    private static func deviceModelIdentifier() -> String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"],
           !simulated.isEmpty {
            return "\(simulated) (Simulator)"
        }
        var info = utsname()
        _ = uname(&info)
        let identifier = withUnsafeBytes(of: &info.machine) { raw -> String in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return identifier.isEmpty ? "Unknown" : identifier
    }

    private static func installedDepthTierSummary() -> String {
        let root = ModelDownloader.defaultModelsRootDirectory()
        let fileManager = FileManager.default
        let installed = DepthPro2ModelTier.allCases.filter { tier in
            let url = ModelDownloader.compiledModelURL(in: root, manifest: .depthPro2(for: tier))
            return fileManager.fileExists(atPath: url.path)
        }
        return installed.isEmpty ? "none" : installed.map(\.shortName).joined(separator: ", ")
    }

    private static func fovHeadInstalled() -> Bool {
        let root = ModelDownloader.defaultModelsRootDirectory()
        let url = ModelDownloader.compiledFOVModelURL(in: root)
        return FileManager.default.fileExists(atPath: url.path)
    }

    private static func makeEnvironmentHeader() -> String {
        let bootstrap = CineGlassBootstrapInfo.current
        let memory = MemoryBudgetMonitor.current()
        let version = ProcessInfo.processInfo.operatingSystemVersionString
        let footprintMB = currentPhysFootprintMB()
        let startedFormatter = DateFormatter()
        startedFormatter.locale = Locale(identifier: "en_US_POSIX")
        startedFormatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let started = startedFormatter.string(from: Date())
        let breadcrumb = ActionBreadcrumb.lastRecorded() ?? "none"
        let tiers = installedDepthTierSummary()
        let fov = fovHeadInstalled() ? "installed" : "not installed"
        return """
        \(headerStart)
        Started: \(started)
        App: \(bootstrap.appName) \(bootstrap.marketingVersion) (\(bootstrap.buildNumber))
        Device: \(deviceModelIdentifier())
        iOS: \(version)
        Physical RAM: \(Int(memory.totalPhysicalBytes / 1_000_000)) MB
        Available RAM: \(Int(memory.availableBytes / 1_000_000)) MB
        Phys Footprint: \(footprintMB) MB
        Depth Pro 2 installed tiers: \(tiers)
        depthpro2-fov: \(fov)
        Last breadcrumb: \(breadcrumb)
        \(headerEnd)

        """
    }

    // MARK: - Locked file operations

    private func startNewSessionLocked() {
        closeHandleLocked()
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: currentURL.path) {
            if fileManager.fileExists(atPath: previousURL.path) {
                do {
                    _ = try fileManager.replaceItemAt(previousURL, withItemAt: currentURL)
                } catch {
                    try? fileManager.removeItem(at: previousURL)
                    try? fileManager.moveItem(at: currentURL, to: previousURL)
                }
            } else {
                try? fileManager.moveItem(at: currentURL, to: previousURL)
            }
        }
        headerText = Self.makeEnvironmentHeader()
        headerData = Data(headerText.utf8)
        do {
            try headerData.write(to: currentURL, options: .atomic)
            let handle = try FileHandle(forWritingTo: currentURL)
            _ = try handle.seekToEnd()
            fileHandle = handle
            currentSize = headerData.count
        } catch {
            fileHandle = nil
            currentSize = 0
        }
        sessionActive = true
    }

    private func ensureSessionActiveLocked() {
        if !sessionActive {
            startNewSessionLocked()
        } else if fileHandle == nil {
            openHandleLocked()
        }
    }

    private func openHandleLocked() {
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: currentURL.path) {
            if headerData.isEmpty {
                headerText = Self.makeEnvironmentHeader()
                headerData = Data(headerText.utf8)
            }
            try? headerData.write(to: currentURL, options: .atomic)
        }
        do {
            let handle = try FileHandle(forWritingTo: currentURL)
            _ = try handle.seekToEnd()
            fileHandle = handle
            let existing = (try? Data(contentsOf: currentURL))?.count ?? headerData.count
            currentSize = existing
        } catch {
            fileHandle = nil
        }
    }

    private func closeHandleLocked() {
        if let handle = fileHandle {
            try? handle.synchronize()
            try? handle.close()
        }
        fileHandle = nil
    }

    private func appendLocked(_ line: String, flush: Bool) {
        var data = Data(line.utf8)
        if data.count > maxLogBytes / 2 {
            // Never let one oversized line blow past the cap; keep its newest tail aligned to a
            // UTF-8 scalar boundary so a multibyte character is never split in half.
            var tail = Data(data.suffix(maxLogBytes / 2))
            while let first = tail.first, first & 0xC0 == 0x80 {
                tail.removeFirst()
            }
            data = tail
        }
        if currentSize + data.count > maxLogBytes {
            rolloverLocked(reserving: data.count)
        }
        guard let handle = fileHandle else { return }
        do {
            try handle.write(contentsOf: data)
            currentSize += data.count
            if flush {
                try? handle.synchronize()
            }
        } catch {
            closeHandleLocked()
            openHandleLocked()
            if let reopened = fileHandle {
                do {
                    try reopened.write(contentsOf: data)
                    currentSize += data.count
                    if flush {
                        try? reopened.synchronize()
                    }
                } catch {
                    // Best-effort logging: a failed retry leaves the handle for the next write.
                }
            }
        }
    }

    /// Compacts `session-current.log` to `header + most recent tail` so the file never exceeds
    /// `maxLogBytes`, preserving the environment header and the newest entries.
    private func rolloverLocked(reserving newLineBytes: Int) {
        closeHandleLocked()
        let headerCount = headerData.count
        let existing = (try? Data(contentsOf: currentURL)) ?? Data()
        var remainder = existing
        if existing.count >= headerCount, !headerData.isEmpty, existing.prefix(headerCount) == headerData {
            remainder = existing.subdata(in: headerCount..<existing.count)
        }
        let availableForTail = max(maxLogBytes - headerCount - newLineBytes, 0)
        let tailBudget = availableForTail * 3 / 4
        var tail: Data
        if remainder.count > tailBudget {
            tail = Data(remainder.suffix(tailBudget))
            if let newlineIndex = tail.firstIndex(of: UInt8(ascii: "\n")),
               newlineIndex < tail.endIndex {
                tail = Data(tail[tail.index(after: newlineIndex)...])
            }
        } else {
            tail = remainder
        }
        var rebuilt = Data()
        rebuilt.append(headerData)
        rebuilt.append(tail)
        if rebuilt.count > maxLogBytes {
            rebuilt = Data(rebuilt.suffix(maxLogBytes))
        }
        do {
            try rebuilt.write(to: currentURL, options: .atomic)
            currentSize = rebuilt.count
            let handle = try FileHandle(forWritingTo: currentURL)
            _ = try handle.seekToEnd()
            fileHandle = handle
        } catch {
            fileHandle = nil
            currentSize = rebuilt.count
        }
    }

    private static func readText(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
