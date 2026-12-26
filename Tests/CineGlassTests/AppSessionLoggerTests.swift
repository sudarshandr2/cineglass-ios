import Foundation
import Testing
@testable import CineGlass

/// Stage 9B-Fix-2C verification suite for the persistent two-session `AppSessionLogger`:
/// launch rotation + environment header, concurrent logging with 512 KB cap rollover, filtering,
/// and plain-text export bundles.
@Suite("AppSessionLogger persistent two-session logging")
struct AppSessionLoggerTests {
    private static func makeTemporaryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassLogsTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test("startNewSession rotates session-current.log to session-previous.log and writes a fresh environment header")
    func launchRotationMovesCurrentToPrevious() throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let firstRun = AppSessionLogger(directory: directory)
        firstRun.startNewSession()
        firstRun.log(.capture, "first-run-marker-alpha", flushImmediately: true)
        firstRun.flush()
        let firstCurrent = try String(contentsOf: firstRun.currentURL, encoding: .utf8)
        #expect(firstCurrent.contains("first-run-marker-alpha"))

        // Simulate relaunch: a fresh logger instance on the same logs directory rotates the file.
        let secondRun = AppSessionLogger(directory: directory)
        secondRun.startNewSession()

        let previous = try String(contentsOf: secondRun.previousURL, encoding: .utf8)
        #expect(previous == firstCurrent)

        let current = try String(contentsOf: secondRun.currentURL, encoding: .utf8)
        #expect(!current.contains("first-run-marker-alpha"))
        #expect(current.hasPrefix(AppSessionLogger.headerStart))
        #expect(current.contains("App:"))
        #expect(current.contains("Device:"))
        #expect(current.contains("iOS:"))
        #expect(current.contains("Physical RAM:"))
        #expect(current.contains("Available RAM:"))
        #expect(current.contains("Phys Footprint:"))
        #expect(current.contains("Depth Pro 2 installed tiers:"))
        #expect(current.contains("depthpro2-fov:"))
        #expect(current.contains("Last breadcrumb:"))
        #expect(current.contains(AppSessionLogger.headerEnd))

        secondRun.log(.camera, "second-run-marker-beta", flushImmediately: true)
        let updatedCurrent = try String(contentsOf: secondRun.currentURL, encoding: .utf8)
        #expect(updatedCurrent.contains("second-run-marker-beta"))
        #expect(updatedCurrent.contains("] [RAM:"))
        #expect(updatedCurrent.contains("MB] [CAMERA] [INFO] second-run-marker-beta"))
        let previousAfterNewLog = try String(contentsOf: secondRun.previousURL, encoding: .utf8)
        #expect(previousAfterNewLog == firstCurrent)
    }

    @Test("Concurrent multi-task logging writes every line without data races")
    func concurrentLoggingWritesEveryLine() async throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let logger = AppSessionLogger(directory: directory)
        logger.startNewSession()
        let workers = 8
        let linesPerWorker = 120

        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<workers {
                group.addTask {
                    for line in 0..<linesPerWorker {
                        logger.log(
                            .capture,
                            level: .info,
                            "worker-\(worker)-line-\(line) token-W\(worker)L\(line)"
                        )
                    }
                }
            }
        }
        logger.flush()

        let text = try String(contentsOf: logger.currentURL, encoding: .utf8)
        #expect(text.hasPrefix(AppSessionLogger.headerStart))
        for worker in 0..<workers {
            for line in 0..<linesPerWorker {
                #expect(
                    text.contains("token-W\(worker)L\(line)"),
                    "missing worker \(worker) line \(line)"
                )
            }
        }
        let logLineCount = text
            .split(separator: "\n")
            .filter { $0.hasPrefix("[") }
            .count
        #expect(logLineCount == workers * linesPerWorker)
    }

    @Test("512 KB cap keeps the environment header and newest entries on rollover")
    func logCapPreservesHeaderAndNewestEntries() throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let logger = AppSessionLogger(directory: directory)
        #expect(logger.maxLogBytes == 512 * 1024)
        logger.startNewSession()
        let filler = String(repeating: "x", count: 220)
        let totalLines = 3200
        for index in 0..<totalLines {
            logger.log(.depth, level: .info, "cap-line-\(index) \(filler)")
        }
        logger.flush()

        let data = try Data(contentsOf: logger.currentURL)
        #expect(data.count <= logger.maxLogBytes)
        #expect(data.count > 256 * 1024)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.hasPrefix(AppSessionLogger.headerStart))
        #expect(text.contains("Depth Pro 2 installed tiers:"))
        #expect(text.contains("cap-line-\(totalLines - 1) "))
        #expect(!text.contains("cap-line-0 "))
        for offset in 0..<40 {
            #expect(text.contains("cap-line-\(totalLines - 1 - offset) "))
        }
    }

    @Test("Filters, exportBundleText and OSLog helper return formatted non-empty output")
    func filteringAndExportBundle() throws {
        let directory = Self.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let logger = AppSessionLogger(directory: directory)
        logger.startNewSession()
        logger.log(.capture, "capture-event-marker")
        logger.log(.depth, level: .warning, "depth-event-marker")
        logger.log(.camera, "camera-event-marker")
        logger.log(.export, "export-event-marker")
        logger.log(.capture, level: .error, "capture-error-marker")
        logger.flush()

        let raw = logger.logText(scope: .current)
        let errorLines = AppSessionLogger.filteredLogText(raw, filter: .errors)
        #expect(errorLines.contains("capture-error-marker"))
        #expect(errorLines.contains("[ERROR]"))
        #expect(!errorLines.contains("capture-event-marker"))
        #expect(!errorLines.contains("depth-event-marker"))
        #expect(errorLines.contains(AppSessionLogger.headerStart))

        let captureLines = AppSessionLogger.filteredLogText(raw, filter: .capture)
        #expect(captureLines.contains("capture-event-marker"))
        #expect(captureLines.contains("capture-error-marker"))
        #expect(!captureLines.contains("depth-event-marker"))

        let depthLines = AppSessionLogger.filteredLogText(raw, filter: .depth)
        #expect(depthLines.contains("depth-event-marker"))
        #expect(!depthLines.contains("capture-event-marker"))

        let logLine = raw
            .split(separator: "\n")
            .first { $0.contains("capture-event-marker") }
            .map(String.init) ?? ""
        #expect(logLine.hasPrefix("["))
        #expect(logLine.contains("] [RAM:"))
        #expect(logLine.contains("MB] [CAPTURE] [INFO] capture-event-marker"))

        let bundle = logger.exportBundleText(scope: .current)
        #expect(bundle.contains("CineGlass Debug Logs"))
        #expect(bundle.contains("Scope: Current"))
        #expect(bundle.contains(AppSessionLogger.headerStart))
        #expect(bundle.contains("capture-event-marker"))

        let filteredBundle = logger.exportBundleText(scope: .current, filter: .errors)
        #expect(filteredBundle.contains("capture-error-marker"))
        #expect(!filteredBundle.contains("depth-event-marker"))

        let previous = logger.logText(scope: .previous)
        #expect(previous == "No previous session log is stored yet.\n")

        let system = logger.readCurrentProcessOSLogs(limit: 20)
        #expect(!system.isEmpty)
        if system.contains("] [OSLOG] [") {
            let lines = system.split(separator: "\n")
            #expect(lines.allSatisfy { $0.hasPrefix("[") && $0.contains("] [OSLOG] [") })
        } else {
            #expect(
                system.contains("OSLogStore unavailable")
                    || system.contains("No OSLog entries captured")
            )
        }
    }
}
