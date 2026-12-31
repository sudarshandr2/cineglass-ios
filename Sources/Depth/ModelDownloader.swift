import CoreML
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Describes one on-demand CoreML model archive (no binary weights live in git).
struct ModelManifest: Sendable, Equatable, Codable {
    let modelID: String
    let version: String
    /// Remote `.zip` archive URL (GitHub Release asset, mirror, or a local `file://` archive).
    let downloadURL: URL?
    /// Optional lowercase hex SHA-256 digest of the archive. `nil`, empty, or all zeros skips
    /// verification; any other value must be 64 hex characters and is enforced.
    let expectedSHA256: String?
    /// Expected archive byte size (`0` = not enforced).
    let expectedByteSize: Int64
    let archiveFileName: String
    /// Top-level `.mlpackage` directory name inside the zip archive.
    let packageDirectoryName: String

    /// `true` when a real, non-placeholder SHA-256 digest is pinned.
    var hasPinnedDigest: Bool {
        guard let digest = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines),
              digest.count == 64,
              digest.allSatisfy(\.isHexDigit) else {
            return false
        }
        return !digest.allSatisfy { $0 == "0" }
    }

    /// `true` when the digest field is empty or a syntactically valid SHA-256 hex string.
    var hasValidDigestFormat: Bool {
        guard let raw = expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return true
        }
        return raw.count == 64 && raw.allSatisfy(\.isHexDigit)
    }

    // MARK: Apple Depth Pro 2 (`apple/DepthPro2-coreml`) constants

    static let depthPro2ModelID = "depthpro2-s_w4"
    static let depthPro2Version = "1.0.0"
    /// Apple's published package (`depthpro2-s_w4.mlpackage`, 51 MB, research license `apple-amlr`).
    static let depthPro2PackageDirectoryName = "depthpro2-s_w4.mlpackage"
    static let depthPro2ArchiveFileName = "depthpro2-s_w4.mlpackage.zip"
    /// Public Hugging Face repository hosting Apple's published CoreML package (no archive mirror needed).
    static let depthPro2HFRepositoryID = "apple/DepthPro2-coreml"
    static let depthPro2HFRevision = "main"
    /// Recursive tree listing for the `.mlpackage` directory (public, unauthenticated JSON).
    static let depthPro2HFTreeURLString =
        "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-s_w4.mlpackage?recursive=true"
    /// Default URL for the optional **Custom Mirror** field. Empty on purpose: there is no
    /// pre-filled archive URL that could 404 — the 1-tap Hugging Face installer is the default path.
    static let depthPro2DefaultDownloadURLString = ""

    /// CineGlass Depth Pro 2 (`depthpro2-s_w4`) research-licensed model manifest. No weights in git.
    static let depthPro2 = ModelManifest(
        modelID: depthPro2ModelID,
        version: depthPro2Version,
        downloadURL: URL(string: depthPro2DefaultDownloadURLString),
        expectedSHA256: nil,
        expectedByteSize: 0,
        archiveFileName: depthPro2ArchiveFileName,
        packageDirectoryName: depthPro2PackageDirectoryName
    )

    /// Manifest for any of the four official Apple Depth Pro 2 packages (`S` / `B` / `L` / `H+`).
    /// All four are installed 1-tap from the public Hugging Face tree API (no archive mirror).
    static func depthPro2(for tier: DepthPro2ModelTier) -> ModelManifest {
        ModelManifest(
            modelID: tier.modelID,
            version: depthPro2Version,
            downloadURL: nil,
            expectedSHA256: nil,
            expectedByteSize: 0,
            archiveFileName: tier.archiveFileName,
            packageDirectoryName: tier.packageDirectoryName
        )
    }

    /// Shared `depthpro2-fov_512x896` head manifest (installed once, reused by all tiers).
    static let depthPro2FOV = ModelManifest(
        modelID: DepthPro2FOVModel.shared.modelID,
        version: depthPro2Version,
        downloadURL: nil,
        expectedSHA256: nil,
        expectedByteSize: 0,
        archiveFileName: DepthPro2FOVModel.shared.archiveFileName,
        packageDirectoryName: DepthPro2FOVModel.shared.packageDirectoryName
    )

    // MARK: Dedicated compact live-depth model slot (Live View Depth Experiment Lab Approach 2)

    static let liveCompactModelID = LiveDepthCompactModel.shared.modelID
    static let liveCompactPackageDirectoryName = LiveDepthCompactModel.shared.packageDirectoryName
    static let liveCompactArchiveFileName = LiveDepthCompactModel.shared.archiveFileName

    /// Dedicated manifest for `depthpro2-s-compact_w4.mlpackage` (288×384), separate from the
    /// active Edit/Export tier selection.
    static let depthPro2Compact = ModelManifest(
        modelID: LiveDepthCompactModel.shared.modelID,
        version: depthPro2Version,
        downloadURL: nil,
        expectedSHA256: nil,
        expectedByteSize: 0,
        archiveFileName: LiveDepthCompactModel.shared.archiveFileName,
        packageDirectoryName: LiveDepthCompactModel.shared.packageDirectoryName
    )

    /// Builds a compact live model manifest from the Settings HTTPS URL field. Only HTTPS `.zip`
    /// URLs are accepted; optional SHA-256 must be 64 hex characters when present.
    static func liveCompact(downloadURLString: String, sha256Hex: String? = nil) throws -> ModelManifest {
        let trimmedURL = downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            throw ModelDownloaderError.invalidManifest(
                "Enter a valid https:// .zip URL for the Compact Live Model (288×384)."
            )
        }
        guard url.pathExtension.lowercased() == "zip" else {
            throw ModelDownloaderError.invalidManifest(
                "Compact Live Model download URL must point to a .zip archive."
            )
        }
        let digest = (sha256Hex ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !digest.isEmpty {
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
                throw ModelDownloaderError.invalidManifest(
                    "SHA-256 must be 64 hexadecimal characters, or leave it empty."
                )
            }
        }
        return ModelManifest(
            modelID: liveCompactModelID,
            version: depthPro2Version,
            downloadURL: url,
            expectedSHA256: digest.isEmpty ? nil : digest,
            expectedByteSize: 0,
            archiveFileName: liveCompactArchiveFileName,
            packageDirectoryName: liveCompactPackageDirectoryName
        )
    }

    /// Recursive Hugging Face tree listing URL for a specific package tier.
    static func huggingFaceTreeURL(for tier: DepthPro2ModelTier) -> URL? {
        tier.huggingFaceTreeURL
    }

    /// Recursive Hugging Face tree listing URL for the shared FOV head.
    static func huggingFaceTreeURL(for fov: DepthPro2FOVModel) -> URL? {
        fov.huggingFaceTreeURL
    }

    /// Builds a manifest from the user-editable Model Installer fields (URL download path).
    static func depthPro2(
        downloadURLString: String,
        sha256Hex: String? = nil,
        tier: DepthPro2ModelTier = .s
    ) throws -> ModelManifest {
        let trimmedURL = downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "file"].contains(scheme) else {
            throw ModelDownloaderError.invalidManifest(
                "Enter a valid http(s) .zip archive URL (for example a GitHub Release asset or mirror)."
            )
        }
        let digest = (sha256Hex ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !digest.isEmpty {
            guard digest.count == 64, digest.allSatisfy(\.isHexDigit) else {
                throw ModelDownloaderError.invalidManifest(
                    "SHA-256 must be 64 hexadecimal characters, or leave the field empty to skip verification."
                )
            }
        }
        return ModelManifest(
            modelID: tier.modelID,
            version: depthPro2Version,
            downloadURL: url,
            expectedSHA256: digest.isEmpty ? nil : digest,
            expectedByteSize: 0,
            archiveFileName: tier.archiveFileName,
            packageDirectoryName: tier.packageDirectoryName
        )
    }

    /// Returns a copy with a different expected SHA-256 (used by tests and advanced callers).
    func withExpectedSHA256(_ hex: String?) -> ModelManifest {
        ModelManifest(
            modelID: modelID,
            version: version,
            downloadURL: downloadURL,
            expectedSHA256: hex,
            expectedByteSize: expectedByteSize,
            archiveFileName: archiveFileName,
            packageDirectoryName: packageDirectoryName
        )
    }
}

/// User-editable Model Installer fields persisted next to the installed model.
struct ModelInstallerSettings: Sendable, Codable, Equatable {
    var downloadURLString: String
    var sha256Hex: String

    static let `default` = ModelInstallerSettings(
        downloadURLString: ModelManifest.depthPro2DefaultDownloadURLString,
        sha256Hex: ""
    )

    init(downloadURLString: String, sha256Hex: String) {
        self.downloadURLString = downloadURLString
        self.sha256Hex = sha256Hex
    }

    /// Fragment of the retired Stage 7 pre-filled archive URL that returned HTTP 404.
    static let retiredDefaultURLFragment = "github.com/sudarshandr2/cineglass-ios/releases/download/depthpro2"

    /// Clears the retired 404 default while preserving every real custom mirror.
    static func migratedDownloadURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.contains(retiredDefaultURLFragment) {
            return ""
        }
        return trimmed
    }
}

/// Observable lifecycle states for on-demand model installation.
enum ModelAssetState: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double)
    case verifying
    case compiling
    case ready(compiledURL: URL)
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .downloading, .verifying, .compiling: true
        case .notInstalled, .ready, .failed: false
        }
    }
}

/// Errors raised by `ModelDownloader` and its streaming SHA-256 verifier.
enum ModelDownloaderError: Error, LocalizedError, Sendable, Equatable {
    case invalidManifest(String)
    case downloadFailed(String)
    case checksumMismatch(expected: String, actual: String)
    case byteSizeMismatch(expected: Int64, actual: Int64)
    case extractionFailed(String)
    case compilationFailed(String)
    case installInProgress
    case fileSystemFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidManifest(let detail): "Invalid model manifest: \(detail)"
        case .downloadFailed(let detail): "Model download failed: \(detail)"
        case .checksumMismatch(let expected, let actual):
            "SHA-256 verification failed (expected \(expected), got \(actual))."
        case .byteSizeMismatch(let expected, let actual):
            "Model archive size mismatch (expected \(expected) bytes, got \(actual))."
        case .extractionFailed(let detail): "Model archive extraction failed: \(detail)"
        case .compilationFailed(let detail): "CoreML compilation failed: \(detail)"
        case .installInProgress: "A model installation is already in progress."
        case .fileSystemFailed(let detail): "Model file operation failed: \(detail)"
        }
    }
}

/// Pure CryptoKit SHA-256 helper supporting incremental / streaming verification.
struct SHA256Verifier {
    private var hasher = SHA256()

    init() {}

    mutating func update(_ data: Data) {
        hasher.update(data: data)
    }

    mutating func finalize() -> String {
        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", Int($0)) }.joined()
    }

    /// One-shot SHA-256 hex digest.
    static func hashHex(_ data: Data) -> String {
        var verifier = SHA256Verifier()
        verifier.update(data)
        return verifier.finalize()
    }

    /// Returns `true` when `data` hashes to `expectedHex` (case-insensitive).
    static func verify(_ data: Data, expectedHex: String) -> Bool {
        hashHex(data).caseInsensitiveCompare(expectedHex) == .orderedSame
    }

    /// Streams a file in `chunkSize` chunks through `SHA256` (no whole-file buffering).
    static func verify(
        fileAt url: URL,
        expectedHex: String,
        chunkSize: Int = 1 << 20
    ) throws -> (matches: Bool, actualHex: String, byteCount: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var verifier = SHA256Verifier()
        var totalBytes: Int64 = 0
        let readSize = max(chunkSize, 1)
        while true {
            let chunk = try handle.read(upToCount: readSize) ?? Data()
            if chunk.isEmpty { break }
            totalBytes += Int64(chunk.count)
            verifier.update(chunk)
        }
        let actual = verifier.finalize()
        let matches = actual.caseInsensitiveCompare(expectedHex) == .orderedSame
        return (matches, actual, totalBytes)
    }
}

// MARK: - Download progress bridge (URLSessionDownloadDelegate → async/await)

/// Lock-protected single-shot continuation box shared by the download delegate and the caller.
private final class DownloadContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<URL, Error>?
    private var pendingResult: Result<URL, Error>?

    func set(_ continuation: CheckedContinuation<URL, Error>) {
        lock.lock()
        if let result = pendingResult {
            pendingResult = nil
            lock.unlock()
            continuation.resume(with: result)
        } else {
            self.continuation = continuation
            lock.unlock()
        }
    }

    func resume(with result: Result<URL, Error>) {
        lock.lock()
        if let continuation {
            self.continuation = nil
            lock.unlock()
            continuation.resume(with: result)
        } else if pendingResult == nil {
            pendingResult = result
            lock.unlock()
        } else {
            lock.unlock()
        }
    }
}

/// Bridges `URLSessionDownloadDelegate` byte progress and completion into async/await.
/// `didFinishDownloadingTo` moves the temporary archive synchronously before the system
/// reclaims it; every terminal path reports through the single-shot `onComplete` callback.
private final class ModelArchiveDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    /// Fallback byte count (from the Hugging Face tree listing) when the server omits `Content-Length`.
    private let expectedTotalBytes: Int64
    private let onProgress: @Sendable (Double) -> Void
    private let onComplete: @Sendable (Result<URL, Error>) -> Void
    private let lock = NSLock()
    private var finished = false

    init(
        destination: URL,
        expectedTotalBytes: Int64 = 0,
        onProgress: @escaping @Sendable (Double) -> Void,
        onComplete: @escaping @Sendable (Result<URL, Error>) -> Void
    ) {
        self.destination = destination
        self.expectedTotalBytes = expectedTotalBytes
        self.onProgress = onProgress
        self.onComplete = onComplete
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : expectedTotalBytes
        guard expected > 0 else { return }
        let fraction = min(max(Double(totalBytesWritten) / Double(expected), 0), 1)
        onProgress(fraction)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            finish(.failure(ModelDownloaderError.downloadFailed("HTTP \(status)")))
            return
        }
        let fileManager = FileManager.default
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(ModelDownloaderError.fileSystemFailed(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        if let error {
            finish(.failure(ModelDownloaderError.downloadFailed(error.localizedDescription)))
        } else {
            finish(.failure(ModelDownloaderError.downloadFailed("The download finished without producing an archive.")))
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        onComplete(result)
    }
}

/// Swift `actor` managing on-demand download, optional streaming SHA-256 verification, unzip,
/// local Files import (AirDrop / iCloud Drive / On My iPhone), CoreML compilation into
/// `Application Support/CineGlass/Models/DepthPro2/`, and storage cleanup.
///
/// Stage 11A storage durability: models live under `Library/Application Support` (never
/// `Library/Caches` or `tmp`, which iOS may purge under storage pressure), every installed model
/// directory/file is excluded from iCloud Backup (`isExcludedFromBackup = true`), and legacy
/// `Library/Caches` / `Application Support/Models` artifacts migrate in place without re-download.
///
/// Uses `async/await` + `URLSession` exclusively (zero GCD).
actor ModelDownloader {
    static let shared = ModelDownloader()
    static let installerSettingsFileName = "installer.json"
    /// Persisted selected Depth Pro 2 package tier (`S` / `B` / `L` / `H+`).
    static let selectionSettingsFileName = "model-selection.json"

    private let fileManager: FileManager
    let modelsRootDirectory: URL
    private(set) var state: ModelAssetState
    /// Currently selected package tier (restored from disk or auto-picked from physical RAM).
    private(set) var activeTier: DepthPro2ModelTier
    /// Persisted Depth Resolution picker preference (`Auto (Safe)` + five presets
    /// `640×360` / `854×480` / `896×512` / `1138×640` / `1280×720`).
    private(set) var resolutionPreference: DepthPro2ResolutionPreference
    /// Physical RAM used for the recommended tier (injectable for tests).
    private let physicalMemoryBytes: UInt64
    private var continuations: [UUID: AsyncStream<ModelAssetState>.Continuation] = [:]
    private var isInstalling = false

    init(
        modelsRootDirectory: URL? = nil,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        let fileManager = FileManager.default
        self.fileManager = fileManager
        let root: URL
        if let modelsRootDirectory {
            root = modelsRootDirectory
            Self.excludeFromBackup(root, fileManager: fileManager)
        } else {
            root = Self.defaultModelsRootDirectory()
            Self.prepareStorage(at: root, fileManager: fileManager)
        }
        self.modelsRootDirectory = root
        self.physicalMemoryBytes = physicalMemoryBytes
        let recommended = DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
        let tier = Self.resolveInitialTier(root: root, preferred: recommended)
        self.activeTier = tier
        self.resolutionPreference = Self.resolveInitialResolutionPreference(root: root)
        let compiled = Self.compiledModelURL(in: root, manifest: .depthPro2(for: tier))
        if FileManager.default.fileExists(atPath: compiled.path) {
            self.state = .ready(compiledURL: compiled)
        } else {
            self.state = .notInstalled
        }
    }

    /// Canonical durable model storage: `Library/Application Support/CineGlass/Models/DepthPro2/`.
    /// Never `Library/Caches` or `tmp` (iOS purges both under storage pressure).
    nonisolated static func defaultModelsRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library", isDirectory: true)
                .appendingPathComponent("Application Support", isDirectory: true)
        return base
            .appendingPathComponent("CineGlass", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("DepthPro2", isDirectory: true)
    }

    /// Legacy model locations migrated once into the durable Application Support root:
    /// the pre-Stage-11A `Application Support/Models/DepthPro2` directory and any
    /// `Library/Caches` model artifacts iOS could purge overnight.
    nonisolated static func defaultLegacyModelRoots(fileManager: FileManager = .default) -> [URL] {
        var roots: [URL] = []
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(
                appSupport
                    .appendingPathComponent("Models", isDirectory: true)
                    .appendingPathComponent("DepthPro2", isDirectory: true)
            )
        }
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            roots.append(
                caches
                    .appendingPathComponent("Models", isDirectory: true)
                    .appendingPathComponent("DepthPro2", isDirectory: true)
            )
            roots.append(
                caches
                    .appendingPathComponent("CineGlass", isDirectory: true)
                    .appendingPathComponent("Models", isDirectory: true)
                    .appendingPathComponent("DepthPro2", isDirectory: true)
            )
        }
        return roots
    }

    /// Startup/storage-init entry point: creates the durable model root, migrates any legacy
    /// model artifacts without re-download, and excludes the root from iCloud Backup.
    nonisolated static func prepareDefaultStorageIfNeeded(fileManager: FileManager = .default) {
        prepareStorage(at: defaultModelsRootDirectory(), fileManager: fileManager)
    }

    /// Safe, idempotent storage preparation. Creates `root`, moves/merges any artifacts from
    /// `legacyRoots` without overwriting newer files, removes empty legacy folders, and marks the
    /// root plus every installed model directory/file `isExcludedFromBackup = true`.
    /// Returns the number of legacy roots that yielded migrated artifacts.
    @discardableResult
    nonisolated static func prepareStorage(
        at root: URL,
        legacyRoots: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> Int {
        let roots = legacyRoots ?? defaultLegacyModelRoots(fileManager: fileManager)
        let rootExisted = fileManager.fileExists(atPath: root.path)
        try? fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        var migratedRoots = 0
        var sawLegacyRoot = false
        for legacy in roots where fileManager.fileExists(atPath: legacy.path) {
            sawLegacyRoot = true
            if migrateLegacyContents(from: legacy, to: root, fileManager: fileManager) {
                migratedRoots += 1
            }
            removeEmptyLegacyDirectory(legacy, fileManager: fileManager)
        }
        // Recursive enumeration runs on first creation or when legacy artifacts migrated; on
        // later launches with an already-excluded root only the root URL flag is refreshed.
        if !rootExisted || sawLegacyRoot {
            excludeFromBackup(root, fileManager: fileManager)
        } else {
            markExcludedFromBackup(root)
        }
        return migratedRoots
    }

    /// Recursively marks `url` and every contained directory/file `isExcludedFromBackup = true`
    /// so downloaded CoreML weights stay on-device without inflating iCloud Backup.
    nonisolated static func excludeFromBackup(_ url: URL, fileManager: FileManager = .default) {
        markExcludedFromBackup(url)
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let enumerator = fileManager.enumerator(
                  at: url,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: []
              ) else {
            return
        }
        for case let child as URL in enumerator {
            markExcludedFromBackup(child)
        }
    }

    private nonisolated static func markExcludedFromBackup(_ url: URL) {
        var mutable = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? mutable.setResourceValues(values)
    }

    /// Moves missing items from `legacy` into `destination` (merging same-name directories),
    /// preserving any existing destination file instead of overwriting it.
    private nonisolated static func migrateLegacyContents(
        from legacy: URL,
        to destination: URL,
        fileManager: FileManager
    ) -> Bool {
        guard let items = try? fileManager.contentsOfDirectory(
            at: legacy,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return false
        }
        var movedAny = false
        for item in items {
            var isDirectory: ObjCBool = false
            let itemIsDirectory = fileManager.fileExists(atPath: item.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
            // A legacy folder already named `DepthPro2` merges into the `DepthPro2` root instead
            // of nesting as `DepthPro2/DepthPro2`.
            if itemIsDirectory, item.lastPathComponent == destination.lastPathComponent {
                if migrateLegacyContents(from: item, to: destination, fileManager: fileManager) {
                    movedAny = true
                }
                removeIfEmpty(item, fileManager: fileManager)
                continue
            }
            let target = destination.appendingPathComponent(item.lastPathComponent, isDirectory: itemIsDirectory)
            if !fileManager.fileExists(atPath: target.path) {
                do {
                    try fileManager.moveItem(at: item, to: target)
                    movedAny = true
                } catch {
                    if (try? fileManager.copyItem(at: item, to: target)) != nil {
                        try? fileManager.removeItem(at: item)
                        movedAny = true
                    } else {
                        try? fileManager.removeItem(at: target)
                    }
                }
            } else if itemIsDirectory {
                if migrateLegacyContents(from: item, to: target, fileManager: fileManager) {
                    movedAny = true
                }
                removeIfEmpty(item, fileManager: fileManager)
            } else {
                // Destination already holds a file with this name; keep it and drop the stale copy.
                try? fileManager.removeItem(at: item)
            }
        }
        return movedAny
    }

    private nonisolated static func removeIfEmpty(_ url: URL, fileManager: FileManager) {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: url.path),
              contents.isEmpty else {
            return
        }
        try? fileManager.removeItem(at: url)
    }

    /// Removes a now-empty legacy model folder and empty `Models` / `CineGlass` parents without
    /// ever touching `Library`, `Caches`, or `Application Support` themselves.
    private nonisolated static func removeEmptyLegacyDirectory(_ legacy: URL, fileManager: FileManager) {
        var current = legacy
        var depth = 0
        while depth < 3 {
            guard let contents = try? fileManager.contentsOfDirectory(atPath: current.path),
                  contents.isEmpty else {
                return
            }
            try? fileManager.removeItem(at: current)
            let parent = current.deletingLastPathComponent()
            let name = parent.lastPathComponent
            guard name == "Models" || name == "CineGlass" else { return }
            current = parent
            depth += 1
        }
    }

    /// Destination path for the compiled `.mlmodelc` bundle.
    nonisolated static func compiledModelURL(
        in root: URL,
        manifest: ModelManifest = .depthPro2
    ) -> URL {
        root.appendingPathComponent("\(manifest.modelID).mlmodelc", isDirectory: true)
    }

    /// Destination path for the shared compiled `depthpro2-fov_512x896.mlmodelc` head.
    nonisolated static func compiledFOVModelURL(in root: URL) -> URL {
        compiledModelURL(in: root, manifest: .depthPro2FOV)
    }

    /// Destination path for the dedicated compiled compact live model
    /// (`depthpro2-s-compact_w4.mlmodelc`).
    nonisolated static func compiledCompactLiveModelURL(in root: URL) -> URL {
        compiledModelURL(in: root, manifest: .depthPro2Compact)
    }

    /// Persisted Depth Resolution preference (`auto` / five `res_*` buckets), stored alongside
    /// the active tier in `model-selection.json`. Legacy persisted raw values decode cleanly.
    nonisolated static func resolveInitialResolutionPreference(root: URL) -> DepthPro2ResolutionPreference {
        let selectionURL = root.appendingPathComponent(selectionSettingsFileName)
        guard let data = try? Data(contentsOf: selectionURL),
              let stored = try? JSONDecoder().decode([String: String].self, from: data),
              let raw = stored["resolution"] else {
            return .auto
        }
        return DepthPro2ResolutionPreference(persistedRawValue: raw)
    }

    /// Initial tier: persisted user selection → recommended tier if installed → first installed
    /// package → recommended tier for this device's physical RAM (S on iPhones).
    nonisolated static func resolveInitialTier(root: URL, preferred: DepthPro2ModelTier) -> DepthPro2ModelTier {
        let selectionURL = root.appendingPathComponent(selectionSettingsFileName)
        if let data = try? Data(contentsOf: selectionURL),
           let stored = try? JSONDecoder().decode([String: String].self, from: data),
           let raw = stored["tier"],
           let saved = DepthPro2ModelTier(rawValue: raw) {
            return saved
        }
        let fileManager = FileManager.default
        let order: [DepthPro2ModelTier] = [preferred] + DepthPro2ModelTier.allCases.filter { $0 != preferred }
        for tier in order {
            let compiled = compiledModelURL(in: root, manifest: ModelManifest.depthPro2(for: tier))
            if fileManager.fileExists(atPath: compiled.path) {
                return tier
            }
        }
        return preferred
    }

    private nonisolated static func persistSelection(
        _ tier: DepthPro2ModelTier,
        resolution: DepthPro2ResolutionPreference,
        root: URL
    ) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode([
                "tier": tier.rawValue,
                "resolution": resolution.rawValue
            ])
            try data.write(to: root.appendingPathComponent(selectionSettingsFileName), options: .atomic)
        } catch {
            // Selection persistence is best-effort; the in-memory tier still drives this session.
        }
    }

    /// Current lifecycle state.
    func currentState() -> ModelAssetState {
        state
    }

    /// Currently selected package tier.
    func currentTier() -> DepthPro2ModelTier {
        activeTier
    }

    /// Currently persisted Depth Resolution preference.
    func currentResolutionPreference() -> DepthPro2ResolutionPreference {
        resolutionPreference
    }

    /// Persists the Depth Resolution picker choice alongside the active tier.
    @discardableResult
    func selectResolutionPreference(
        _ preference: DepthPro2ResolutionPreference
    ) -> DepthPro2ResolutionPreference {
        resolutionPreference = preference
        Self.persistSelection(activeTier, resolution: preference, root: modelsRootDirectory)
        return preference
    }

    /// Recommended package tier for this device's physical RAM (B on 10+ GB, S otherwise).
    func recommendedTier() -> DepthPro2ModelTier {
        DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
    }

    /// Compiled `.mlmodelc` URL for one package tier (whether or not it exists on disk).
    nonisolated func compiledModelURL(for tier: DepthPro2ModelTier) -> URL {
        Self.compiledModelURL(in: modelsRootDirectory, manifest: .depthPro2(for: tier))
    }

    /// Compiled `.mlmodelc` URL for the shared FOV head (one install reused by every tier).
    nonisolated func compiledFOVModelURL() -> URL {
        Self.compiledFOVModelURL(in: modelsRootDirectory)
    }

    /// `true` when the shared `depthpro2-fov_512x896` head is compiled and present on disk.
    func isFOVModelInstalled() -> Bool {
        fileManager.fileExists(atPath: compiledFOVModelURL().path)
    }

    /// Compiled `.mlmodelc` URL for the dedicated compact live model.
    nonisolated func compiledCompactLiveModelURL() -> URL {
        Self.compiledCompactLiveModelURL(in: modelsRootDirectory)
    }

    /// `true` when `depthpro2-s-compact_w4.mlmodelc` is compiled and present on disk.
    func isCompactLiveModelInstalled() -> Bool {
        fileManager.fileExists(atPath: compiledCompactLiveModelURL().path)
    }

    /// Downloads, verifies, extracts and compiles the compact live model from an HTTPS `.zip`
    /// URL without altering the active Edit/Export package tier.
    @discardableResult
    func installCompactLiveModel(downloadURLString: String, sha256Hex: String? = nil) async throws -> URL {
        let manifest = try ModelManifest.liveCompact(downloadURLString: downloadURLString, sha256Hex: sha256Hex)
        let destination = try await install(manifest: manifest)
        _ = refreshActiveTierState()
        return destination
    }

    /// Installs a local `.zip`, `.mlpackage`, or `.mlmodelc` as the dedicated compact live model
    /// slot (uses the exact compact model id regardless of the picked bundle's filename).
    @discardableResult
    func installCompactLiveModelFromLocalFile(_ sourceURL: URL) async throws -> URL {
        let destination = try await installFromLocalFile(sourceURL, asCompactLiveModel: true)
        _ = refreshActiveTierState()
        return destination
    }

    /// Switches the active Depth Pro 2 package (S / B / L / H+), persists the choice, and
    /// publishes the new lifecycle state (`.ready` when that tier is already installed, otherwise
    /// `.notInstalled`; the estimator falls back to the installed/default tier until downloaded).
    @discardableResult
    func selectTier(_ tier: DepthPro2ModelTier) -> ModelAssetState {
        activeTier = tier
        Self.persistSelection(tier, resolution: resolutionPreference, root: modelsRootDirectory)
        let compiled = compiledModelURL(for: tier)
        let newState: ModelAssetState = fileManager.fileExists(atPath: compiled.path)
            ? .ready(compiledURL: compiled)
            : .notInstalled
        setState(newState)
        return newState
    }

    /// Re-checks disk for the active tier's compiled model and updates the published state.
    @discardableResult
    func refreshActiveTierState() -> ModelAssetState {
        let compiled = compiledModelURL(for: activeTier)
        if fileManager.fileExists(atPath: compiled.path) {
            let ready = ModelAssetState.ready(compiledURL: compiled)
            setState(ready)
            return ready
        }
        if state != .notInstalled {
            setState(.notInstalled)
        }
        return .notInstalled
    }

    /// Tiers whose compiled `.mlmodelc` currently exists on disk.
    func installedTiers() -> [DepthPro2ModelTier] {
        DepthPro2ModelTier.allCases.filter { tier in
            fileManager.fileExists(atPath: compiledModelURL(for: tier).path)
        }
    }

    /// Streams lifecycle transitions beginning with the current state.
    func stateStream() -> AsyncStream<ModelAssetState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<ModelAssetState>.makeStream()
        continuations[id] = continuation
        continuation.yield(state)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                _ = await self?.removeContinuation(id)
            }
        }
        return stream
    }

    // MARK: - Installer settings (editable URL + optional SHA-256)

    func loadInstallerSettings() -> ModelInstallerSettings {
        let url = modelsRootDirectory.appendingPathComponent(Self.installerSettingsFileName)
        guard let data = try? Data(contentsOf: url),
              let settings = try? JSONDecoder().decode(ModelInstallerSettings.self, from: data) else {
            return .default
        }
        // Migrate the retired Stage 7 default archive URL (HTTP 404) to the empty Custom Mirror field.
        return ModelInstallerSettings(
            downloadURLString: ModelInstallerSettings.migratedDownloadURL(settings.downloadURLString),
            sha256Hex: settings.sha256Hex
        )
    }

    func saveInstallerSettings(_ settings: ModelInstallerSettings) {
        let url = modelsRootDirectory.appendingPathComponent(Self.installerSettingsFileName)
        do {
            try fileManager.createDirectory(at: modelsRootDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(settings).write(to: url, options: .atomic)
        } catch {
            // Settings persistence is best-effort; installation still proceeds with in-memory values.
        }
    }

    /// Saves the edited fields and downloads + verifies + compiles the archive they describe.
    @discardableResult
    func installFromSettings(_ settings: ModelInstallerSettings, tier: DepthPro2ModelTier? = nil) async throws -> URL {
        saveInstallerSettings(settings)
        let manifest = try ModelManifest.depthPro2(
            downloadURLString: settings.downloadURLString,
            sha256Hex: settings.sha256Hex,
            tier: tier ?? activeTier
        )
        return try await install(manifest: manifest)
    }

    // MARK: - Direct Hugging Face install (1-tap, no archive mirror)

    /// One-tap install of Apple's `apple/DepthPro2-coreml` package straight from the public
    /// Hugging Face Hub.
    ///
    /// Queries the recursive tree JSON, downloads every regular file under
    /// `depthpro2-s_w4.mlpackage/` into `Application Support/CineGlass/Models/DepthPro2/depthpro2-s_w4.mlpackage/`
    /// while streaming combined byte-level progress (`0% → 100%`) to `.downloading(progress:)`,
    /// verifies Git LFS SHA-256 digests when the Hub reports them, then compiles the package with
    /// `MLModel.compileModel(at:)` and moves the compiled bundle into `depthpro2-s_w4.mlmodelc`.
    ///
    /// - Parameters:
    ///   - repositoryID: Hugging Face repo id (`apple/DepthPro2-coreml`).
    ///   - revision: Branch / commit / tag (`main`).
    ///   - treeURL: Tree listing URL; when `nil` the failure is reported through `.failed`.
    ///   - resolveBaseURL: Optional origin override for the `<repo>/resolve/<revision>/<path>` URLs
    ///     (used by local integration fixtures; defaults to `https://huggingface.co`).
    @discardableResult
    func installFromHuggingFace(
        repositoryID: String = ModelManifest.depthPro2HFRepositoryID,
        revision: String = ModelManifest.depthPro2HFRevision,
        treeURL: URL? = nil,
        resolveBaseURL: URL? = nil,
        tier: DepthPro2ModelTier? = nil
    ) async throws -> URL {
        if isInstalling {
            throw ModelDownloaderError.installInProgress
        }
        isInstalling = true
        defer { isInstalling = false }

        let resolvedTier = tier ?? activeTier
        let manifest = ModelManifest.depthPro2(for: resolvedTier)
        let resolvedTreeURL = treeURL ?? resolvedTier.huggingFaceTreeURL
        let destination = try await performHuggingFaceInstall(
            manifest: manifest,
            treeURL: resolvedTreeURL,
            repositoryID: repositoryID,
            revision: revision,
            resolveBaseURL: resolveBaseURL
        )
        activeTier = resolvedTier
        Self.persistSelection(resolvedTier, resolution: resolutionPreference, root: modelsRootDirectory)
        setState(.ready(compiledURL: destination))
        return destination
    }

    /// Installs the single shared `depthpro2-fov_512x896` head once; every depth tier reuses it.
    /// Does not change the active depth tier.
    @discardableResult
    func installFOVFromHuggingFace(
        repositoryID: String = ModelManifest.depthPro2HFRepositoryID,
        revision: String = ModelManifest.depthPro2HFRevision,
        treeURL: URL? = nil,
        resolveBaseURL: URL? = nil
    ) async throws -> URL {
        if isInstalling {
            throw ModelDownloaderError.installInProgress
        }
        isInstalling = true
        defer { isInstalling = false }

        let fov = DepthPro2FOVModel.shared
        let destination = try await performHuggingFaceInstall(
            manifest: .depthPro2FOV,
            treeURL: treeURL ?? fov.huggingFaceTreeURL,
            repositoryID: repositoryID,
            revision: revision,
            resolveBaseURL: resolveBaseURL
        )
        _ = refreshActiveTierState()
        return destination
    }

    /// Shared Hugging Face tree → staged files → Git LFS SHA-256 verify → CoreML compile pipeline.
    /// Caller owns the `isInstalling` guard and final active-state publication.
    private func performHuggingFaceInstall(
        manifest: ModelManifest,
        treeURL: URL?,
        repositoryID: String,
        revision: String,
        resolveBaseURL: URL?
    ) async throws -> URL {
        let stagedPackage = modelsRootDirectory
            .appendingPathComponent(manifest.packageDirectoryName, isDirectory: true)
        do {
            guard let treeURL else {
                throw ModelDownloaderError.invalidManifest("No Hugging Face tree URL is configured.")
            }
            try fileManager.createDirectory(at: modelsRootDirectory, withIntermediateDirectories: true)
            setState(.downloading(progress: 0.0))

            // --- 1. Tree JSON → resolved file roster ------------------------------
            let treeData: Data
            do {
                treeData = try await fetchHuggingFaceTree(from: treeURL)
            } catch let error as ModelDownloaderError {
                throw error
            } catch {
                throw ModelDownloaderError.downloadFailed(
                    "Hugging Face tree request failed: \(error.localizedDescription)"
                )
            }
            let entries: [HuggingFaceTreeEntry]
            do {
                entries = try HuggingFaceTreeParser.parse(treeData)
            } catch {
                throw ModelDownloaderError.invalidManifest(
                    (error as? LocalizedError)?.errorDescription ?? "Unreadable Hugging Face tree response."
                )
            }
            let files: [HuggingFaceFile]
            do {
                files = try HuggingFaceTreeParser.files(
                    in: entries,
                    under: manifest.packageDirectoryName,
                    repositoryID: repositoryID,
                    revision: revision,
                    baseURL: resolveBaseURL
                )
            } catch {
                throw ModelDownloaderError.extractionFailed(
                    (error as? LocalizedError)?.errorDescription ?? "The Hugging Face tree listed no package files."
                )
            }
            guard HuggingFaceTreeParser.containsManifest(files) else {
                throw ModelDownloaderError.extractionFailed(
                    "The Hugging Face tree did not list \(manifest.packageDirectoryName)/Manifest.json."
                )
            }
            let totalBytes = max(HuggingFaceTreeParser.totalBytes(files), 1)

            // --- 2. Stage every file into Application Support/CineGlass/Models/DepthPro2/<package> ---
            if fileManager.fileExists(atPath: stagedPackage.path) {
                try fileManager.removeItem(at: stagedPackage)
            }
            try fileManager.createDirectory(at: stagedPackage, withIntermediateDirectories: true)

            var completedBytes: Int64 = 0
            for file in files {
                try Task.checkCancellation()
                let destination = stagedPackage.appendingPathComponent(file.relativePath, isDirectory: false)
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                let baseFraction = Double(completedBytes) / Double(totalBytes)
                let span = Double(file.size) / Double(totalBytes)
                _ = try await downloadRemoteFile(
                    from: file.downloadURL,
                    to: destination,
                    expectedBytes: file.size
                ) { [weak self] fileFraction in
                    let overall = min(max(baseFraction + span * fileFraction, 0), 1)
                    Task { [weak self] in
                        await self?.reportDownloadProgress(overall)
                    }
                }
                if let expected = file.sha256 {
                    let verification: (matches: Bool, actualHex: String, byteCount: Int64)
                    do {
                        verification = try SHA256Verifier.verify(fileAt: destination, expectedHex: expected)
                    } catch {
                        throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
                    }
                    guard verification.matches else {
                        throw ModelDownloaderError.checksumMismatch(
                            expected: expected,
                            actual: verification.actualHex
                        )
                    }
                    if file.size > 0, verification.byteCount != file.size {
                        throw ModelDownloaderError.byteSizeMismatch(
                            expected: file.size,
                            actual: verification.byteCount
                        )
                    }
                }
                completedBytes += file.size
            }
            setState(.downloading(progress: 1.0))

            Self.excludeFromBackup(stagedPackage, fileManager: fileManager)

            // --- 3. Compile with CoreML and move the compiled bundle into place ----
            guard isModelPackage(stagedPackage) else {
                throw ModelDownloaderError.extractionFailed(
                    "The downloaded \(manifest.packageDirectoryName) is missing its Manifest.json."
                )
            }
            let destination = try installPackage(at: stagedPackage, manifest: manifest)
            try? fileManager.removeItem(at: stagedPackage)
            return destination
        } catch {
            try? fileManager.removeItem(at: stagedPackage)
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setState(.failed(message))
            throw error
        }
    }

    // MARK: - URL download install

    /// Downloads, optionally verifies, extracts and compiles the model archive, streaming each state.
    @discardableResult
    func install(manifest: ModelManifest = .depthPro2) async throws -> URL {
        if isInstalling {
            throw ModelDownloaderError.installInProgress
        }
        isInstalling = true
        defer { isInstalling = false }

        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("CineGlassModel-\(UUID().uuidString)", isDirectory: true)
        do {
            guard manifest.hasValidDigestFormat else {
                throw ModelDownloaderError.invalidManifest("expectedSHA256 must be 64 hex characters.")
            }
            guard !manifest.packageDirectoryName.isEmpty, !manifest.packageDirectoryName.contains("..") else {
                throw ModelDownloaderError.invalidManifest("Invalid package directory name.")
            }
            guard let downloadURL = manifest.downloadURL else {
                throw ModelDownloaderError.invalidManifest("No download URL configured.")
            }
            try fileManager.createDirectory(at: modelsRootDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: temporaryDirectory) }

            // --- Download ---------------------------------------------------------
            setState(.downloading(progress: 0.0))
            let archiveURL: URL
            do {
                archiveURL = try await downloadArchive(
                    from: downloadURL,
                    to: temporaryDirectory.appendingPathComponent(manifest.archiveFileName)
                )
            } catch let error as ModelDownloaderError {
                throw error
            } catch {
                throw ModelDownloaderError.downloadFailed(error.localizedDescription)
            }
            setState(.downloading(progress: 1.0))

            // --- Optional streaming SHA-256 verification ---------------------------
            if manifest.hasPinnedDigest,
               let expected = manifest.expectedSHA256?.trimmingCharacters(in: .whitespacesAndNewlines) {
                setState(.verifying)
                let verification: (matches: Bool, actualHex: String, byteCount: Int64)
                do {
                    verification = try SHA256Verifier.verify(fileAt: archiveURL, expectedHex: expected)
                } catch {
                    throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
                }
                guard verification.matches else {
                    throw ModelDownloaderError.checksumMismatch(
                        expected: expected.lowercased(),
                        actual: verification.actualHex
                    )
                }
                if manifest.expectedByteSize > 0, verification.byteCount != manifest.expectedByteSize {
                    throw ModelDownloaderError.byteSizeMismatch(
                        expected: manifest.expectedByteSize,
                        actual: verification.byteCount
                    )
                }
            }

            // --- Unzip and locate the `.mlpackage` bundle -------------------------
            let extractionDirectory = temporaryDirectory.appendingPathComponent("extracted", isDirectory: true)
            do {
                try ModelZipExtractor.extract(archive: archiveURL, to: extractionDirectory)
            } catch {
                throw ModelDownloaderError.extractionFailed(error.localizedDescription)
            }
            guard let packageURL = locatePackage(in: extractionDirectory, manifest: manifest) else {
                throw ModelDownloaderError.extractionFailed(
                    "Archive did not contain \(manifest.packageDirectoryName)."
                )
            }

            // --- Compile + install -------------------------------------------------
            let destination = try installPackage(at: packageURL, manifest: manifest)
            if manifest.modelID == DepthPro2FOVModel.shared.modelID
                || manifest.modelID == ModelManifest.liveCompactModelID {
                _ = refreshActiveTierState()
            } else {
                if let tier = DepthPro2ModelTier.from(modelID: manifest.modelID) {
                    activeTier = tier
                    Self.persistSelection(tier, resolution: resolutionPreference, root: modelsRootDirectory)
                }
                setState(.ready(compiledURL: destination))
            }
            return destination
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setState(.failed(message))
            throw error
        }
    }

    // MARK: - Local Files import (AirDrop / iCloud Drive / On My iPhone)

    /// Installs a `.zip`, `.mlpackage`, or compiled `.mlmodelc` picked from the Files app,
    /// compiling `.mlpackage` bundles with `MLModel.compileModel(at:)` and marking `.ready`.
    /// Pass `asCompactLiveModel: true` to route the bundle into the dedicated compact live slot.
    @discardableResult
    func installFromLocalFile(
        _ sourceURL: URL,
        asCompactLiveModel: Bool = false
    ) async throws -> URL {
        if isInstalling {
            throw ModelDownloaderError.installInProgress
        }
        isInstalling = true
        defer { isInstalling = false }

        let didStartAccess = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let isCompactImport = asCompactLiveModel
            || sourceURL.lastPathComponent.lowercased().contains("depthpro2-s-compact")
        let isFOVImport = !isCompactImport && sourceURL.lastPathComponent.lowercased().contains("depthpro2-fov")
        let detectedTier = DepthPro2ModelTier.from(modelID: sourceURL.lastPathComponent) ?? activeTier
        let manifest: ModelManifest
        if isCompactImport {
            manifest = .depthPro2Compact
        } else if isFOVImport {
            manifest = .depthPro2FOV
        } else {
            manifest = ModelManifest.depthPro2(for: detectedTier)
        }
        let temporaryDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("CineGlassModelImport-\(UUID().uuidString)", isDirectory: true)
        do {
            let extensionName = sourceURL.pathExtension.lowercased()
            guard ["zip", "mlpackage", "mlmodelc"].contains(extensionName) else {
                throw ModelDownloaderError.invalidManifest(
                    "Choose a Depth Pro 2 .zip archive or .mlpackage bundle."
                )
            }
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                throw ModelDownloaderError.fileSystemFailed("The selected file is no longer available.")
            }
            try fileManager.createDirectory(at: modelsRootDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: temporaryDirectory) }

            setState(.verifying)
            let packageURL: URL
            if extensionName == "zip" {
                let extractionDirectory = temporaryDirectory.appendingPathComponent("extracted", isDirectory: true)
                do {
                    try ModelZipExtractor.extract(archive: sourceURL, to: extractionDirectory)
                } catch {
                    throw ModelDownloaderError.extractionFailed(error.localizedDescription)
                }
                guard let located = locatePackage(in: extractionDirectory, manifest: manifest) else {
                    throw ModelDownloaderError.extractionFailed(
                        "The archive did not contain a \(manifest.packageDirectoryName) bundle."
                    )
                }
                packageURL = located
            } else if extensionName == "mlpackage" {
                guard isModelPackage(sourceURL) else {
                    throw ModelDownloaderError.extractionFailed(
                        "The .mlpackage bundle is missing its Manifest.json."
                    )
                }
                packageURL = sourceURL
            } else {
                guard isModelPackage(sourceURL) else {
                    throw ModelDownloaderError.extractionFailed(
                        "The .mlmodelc bundle is not a compiled CoreML model."
                    )
                }
                packageURL = sourceURL
            }

            let destination = try installPackage(at: packageURL, manifest: manifest)
            if isCompactImport || isFOVImport {
                _ = refreshActiveTierState()
            } else {
                activeTier = detectedTier
                Self.persistSelection(detectedTier, resolution: resolutionPreference, root: modelsRootDirectory)
                setState(.ready(compiledURL: destination))
            }
            return destination
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setState(.failed(message))
            throw error
        }
    }

    // MARK: - Remove installed model

    /// Removes the compiled `.mlmodelc` (and any staged package) and resets state to `.notInstalled`.
    func deleteInstalledModel(for manifest: ModelManifest = .depthPro2) throws {
        let destination = Self.compiledModelURL(in: modelsRootDirectory, manifest: manifest)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            let stagedPackage = modelsRootDirectory
                .appendingPathComponent(manifest.packageDirectoryName, isDirectory: true)
            if fileManager.fileExists(atPath: stagedPackage.path) {
                try fileManager.removeItem(at: stagedPackage)
            }
            _ = refreshActiveTierState()
        } catch {
            throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
        }
    }

    /// Removes every installed Depth Pro 2 package (S / B / L / H+), the shared FOV head and
    /// staged `.mlpackage` directories.
    func deleteAllInstalledModels() throws {
        do {
            for tier in DepthPro2ModelTier.allCases {
                let destination = compiledModelURL(for: tier)
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                let staged = modelsRootDirectory.appendingPathComponent(tier.packageDirectoryName, isDirectory: true)
                if fileManager.fileExists(atPath: staged.path) {
                    try fileManager.removeItem(at: staged)
                }
            }
            let fov = DepthPro2FOVModel.shared
            let fovDestination = compiledFOVModelURL()
            if fileManager.fileExists(atPath: fovDestination.path) {
                try fileManager.removeItem(at: fovDestination)
            }
            let stagedFOV = modelsRootDirectory.appendingPathComponent(fov.packageDirectoryName, isDirectory: true)
            if fileManager.fileExists(atPath: stagedFOV.path) {
                try fileManager.removeItem(at: stagedFOV)
            }
            let compact = ModelManifest.depthPro2Compact
            let compactDestination = Self.compiledCompactLiveModelURL(in: modelsRootDirectory)
            if fileManager.fileExists(atPath: compactDestination.path) {
                try fileManager.removeItem(at: compactDestination)
            }
            let stagedCompact = modelsRootDirectory.appendingPathComponent(
                compact.packageDirectoryName,
                isDirectory: true
            )
            if fileManager.fileExists(atPath: stagedCompact.path) {
                try fileManager.removeItem(at: stagedCompact)
            }
            _ = refreshActiveTierState()
        } catch {
            throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
        }
    }

    // MARK: - Installation helpers

    private func downloadArchive(from url: URL, to destination: URL) async throws -> URL {
        try await downloadRemoteFile(from: url, to: destination, expectedBytes: 0) { [weak self] fraction in
            Task { [weak self] in
                await self?.reportDownloadProgress(fraction)
            }
        }
    }

    /// Downloads one remote file with byte-level `URLSessionDownloadDelegate` progress (or copies
    /// a local `file://` fixture). Used for both `.zip` archives and each Hugging Face package file.
    private func downloadRemoteFile(
        from url: URL,
        to destination: URL,
        expectedBytes: Int64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        if url.isFileURL {
            do {
                try fileManager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: url, to: destination)
                onProgress(1.0)
                return destination
            } catch {
                throw ModelDownloaderError.downloadFailed(error.localizedDescription)
            }
        }
        let box = DownloadContinuationBox()
        let delegate = ModelArchiveDownloadDelegate(
            destination: destination,
            expectedTotalBytes: expectedBytes,
            onProgress: onProgress,
            onComplete: { result in
                box.resume(with: result)
            }
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 900
        let downloadSession = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        let task = downloadSession.downloadTask(with: url)
        defer { downloadSession.finishTasksAndInvalidate() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                box.set(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// Fetches the public Hugging Face tree JSON (or reads a local `file://` fixture).
    private func fetchHuggingFaceTree(from url: URL) async throws -> Data {
        if url.isFileURL {
            return try Data(contentsOf: url)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ModelDownloaderError.downloadFailed("Hugging Face tree request returned HTTP \(http.statusCode).")
        }
        return data
    }

    private func reportDownloadProgress(_ fraction: Double) {
        let clamped = min(max(fraction, 0), 1)
        guard case .downloading(let current) = state else { return }
        if clamped <= current { return }
        if clamped < 1, clamped - current < 0.004 { return }
        setState(.downloading(progress: clamped))
    }

    /// Compiles a `.mlpackage` bundle (or copies a compiled `.mlmodelc`) into `modelsRootDirectory`.
    private func installPackage(at packageURL: URL, manifest: ModelManifest) throws -> URL {
        let destination = Self.compiledModelURL(in: modelsRootDirectory, manifest: manifest)
        if packageURL.pathExtension.lowercased() == "mlmodelc" {
            do {
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: packageURL, to: destination)
            } catch {
                throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
            }
            Self.excludeFromBackup(destination, fileManager: fileManager)
            Self.excludeFromBackup(modelsRootDirectory, fileManager: fileManager)
            return destination
        }
        setState(.compiling)
        let compiledTemp: URL
        do {
            compiledTemp = try autoreleasepool {
                try MLModel.compileModel(at: packageURL)
            }
        } catch {
            throw ModelDownloaderError.compilationFailed(error.localizedDescription)
        }
        do {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            do {
                try fileManager.moveItem(at: compiledTemp, to: destination)
            } catch {
                try fileManager.copyItem(at: compiledTemp, to: destination)
            }
        } catch {
            throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
        }
        Self.excludeFromBackup(destination, fileManager: fileManager)
        Self.excludeFromBackup(modelsRootDirectory, fileManager: fileManager)
        return destination
    }

    /// Finds the `.mlpackage` bundle inside an extracted archive (root or up to any nesting depth),
    /// preferring `manifest.packageDirectoryName`.
    private func locatePackage(in root: URL, manifest: ModelManifest) -> URL? {
        let direct = root.appendingPathComponent(manifest.packageDirectoryName, isDirectory: true)
        if isModelPackage(direct) {
            return direct
        }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }
        var fallback: URL?
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "mlpackage" else { continue }
            enumerator.skipDescendants()
            guard isModelPackage(url) else { continue }
            if url.lastPathComponent == manifest.packageDirectoryName {
                return url
            }
            if fallback == nil {
                fallback = url
            }
        }
        return fallback
    }

    /// `true` when `url` is a CoreML package directory (`.mlpackage` with `Manifest.json`, or `.mlmodelc`).
    private func isModelPackage(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return false
        }
        if url.pathExtension.lowercased() == "mlmodelc" {
            return true
        }
        let manifestURL = url.appendingPathComponent("Manifest.json", isDirectory: false)
        return fileManager.fileExists(atPath: manifestURL.path)
    }

    private func setState(_ newState: ModelAssetState) {
        state = newState
        for continuation in continuations.values {
            continuation.yield(newState)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }
}
