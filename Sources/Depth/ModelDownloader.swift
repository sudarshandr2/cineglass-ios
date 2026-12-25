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
    let downloadURL: URL
    /// Lowercase hex SHA-256 digest of the `.mlpackage.zip` archive.
    let expectedSHA256: String
    let expectedByteSize: Int64
    let archiveFileName: String
    /// Top-level `.mlpackage` directory name inside the zip archive.
    let packageDirectoryName: String

    /// Returned `true` when the digest string is a syntactically valid SHA-256 hex string.
    var hasValidDigestFormat: Bool {
        expectedSHA256.count == 64 && expectedSHA256.allSatisfy(\.isHexDigit)
    }

    /// CineGlass Depth Pro 2 (`depthpro2-s_w4`) research-licensed model manifest.
    ///
    /// The download URL/digest are configuration placeholders until the archive is hosted;
    /// update this manifest (or pass a custom one to `ModelDownloader.install(manifest:)`)
    /// without touching any binary checkpoint in git.
    static let depthPro2: ModelManifest = {
        let fallbackURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("depthpro2-s_w4.mlpackage.zip")
        let url = URL(
            string: "https://github.com/cineglass/models/releases/download/depthpro2-s_w4-1.0.0/depthpro2-s_w4.mlpackage.zip"
        ) ?? fallbackURL
        return ModelManifest(
            modelID: "depthpro2-s_w4",
            version: "1.0.0",
            downloadURL: url,
            expectedSHA256: String(repeating: "0", count: 64),
            expectedByteSize: 53_477_376,
            archiveFileName: "depthpro2-s_w4.mlpackage.zip",
            packageDirectoryName: "depthpro2-s_w4.mlpackage"
        )
    }()
}

/// Observable lifecycle states for on-demand model installation.
enum ModelAssetState: Sendable, Equatable {
    case notInstalled
    case downloading(progress: Double)
    case verifying
    case compiling
    case ready(compiledURL: URL)
    case failed(String)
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

/// Swift `actor` managing on-demand download, streaming SHA-256 verification, unzip and
/// CoreML compilation into `Application Support/Models/DepthPro2/`.
///
/// Uses `async/await` + `URLSession` exclusively (zero GCD).
actor ModelDownloader {
    static let shared = ModelDownloader()

    private let session: URLSession
    private let fileManager: FileManager
    let modelsRootDirectory: URL
    private(set) var state: ModelAssetState
    private var continuations: [UUID: AsyncStream<ModelAssetState>.Continuation] = [:]
    private var isInstalling = false

    init(session: URLSession = .shared, modelsRootDirectory: URL? = nil) {
        self.session = session
        self.fileManager = FileManager.default
        let root = modelsRootDirectory ?? Self.defaultModelsRootDirectory()
        self.modelsRootDirectory = root
        let compiled = Self.compiledModelURL(in: root, manifest: .depthPro2)
        if FileManager.default.fileExists(atPath: compiled.path) {
            self.state = .ready(compiledURL: compiled)
        } else {
            self.state = .notInstalled
        }
    }

    /// `Application Support/Models/DepthPro2/`.
    nonisolated static func defaultModelsRootDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base
            .appendingPathComponent("Models", isDirectory: true)
            .appendingPathComponent("DepthPro2", isDirectory: true)
    }

    /// Destination path for the compiled `.mlmodelc` bundle.
    nonisolated static func compiledModelURL(
        in root: URL,
        manifest: ModelManifest = .depthPro2
    ) -> URL {
        root.appendingPathComponent("\(manifest.modelID).mlmodelc", isDirectory: true)
    }

    /// Current lifecycle state.
    func currentState() -> ModelAssetState {
        state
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

    /// Re-checks disk for an already compiled model (for a given manifest).
    @discardableResult
    func refreshInstalledState(for manifest: ModelManifest = .depthPro2) -> ModelAssetState {
        let compiled = Self.compiledModelURL(in: modelsRootDirectory, manifest: manifest)
        if fileManager.fileExists(atPath: compiled.path) {
            let ready = ModelAssetState.ready(compiledURL: compiled)
            setState(ready)
            return ready
        }
        if case .ready = state {
            setState(.notInstalled)
            return .notInstalled
        }
        return state
    }

    /// Downloads, verifies, extracts and compiles the model archive, streaming each state.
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
            try fileManager.createDirectory(at: modelsRootDirectory, withIntermediateDirectories: true)
            try fileManager.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: temporaryDirectory) }

            // --- Download ---------------------------------------------------------
            setState(.downloading(progress: 0.0))
            let archiveURL: URL
            if manifest.downloadURL.isFileURL {
                archiveURL = manifest.downloadURL
            } else {
                var request = URLRequest(url: manifest.downloadURL)
                request.timeoutInterval = 300
                let (downloadedURL, response) = try await session.download(for: request)
                if let http = response as? HTTPURLResponse,
                   !(200..<300).contains(http.statusCode) {
                    throw ModelDownloaderError.downloadFailed("HTTP \(http.statusCode)")
                }
                let localArchive = temporaryDirectory.appendingPathComponent(manifest.archiveFileName)
                try fileManager.moveItem(at: downloadedURL, to: localArchive)
                archiveURL = localArchive
            }
            setState(.downloading(progress: 1.0))

            // --- Streaming SHA-256 verification -----------------------------------
            setState(.verifying)
            let verification: (matches: Bool, actualHex: String, byteCount: Int64)
            do {
                verification = try SHA256Verifier.verify(
                    fileAt: archiveURL,
                    expectedHex: manifest.expectedSHA256
                )
            } catch {
                throw ModelDownloaderError.fileSystemFailed(error.localizedDescription)
            }
            guard verification.matches else {
                throw ModelDownloaderError.checksumMismatch(
                    expected: manifest.expectedSHA256.lowercased(),
                    actual: verification.actualHex
                )
            }
            if manifest.expectedByteSize > 0, verification.byteCount != manifest.expectedByteSize {
                throw ModelDownloaderError.byteSizeMismatch(
                    expected: manifest.expectedByteSize,
                    actual: verification.byteCount
                )
            }

            // --- Unzip and compile -------------------------------------------------
            let extractionDirectory = temporaryDirectory.appendingPathComponent("extracted", isDirectory: true)
            do {
                try ModelZipExtractor.extract(archive: archiveURL, to: extractionDirectory)
            } catch {
                throw ModelDownloaderError.extractionFailed(error.localizedDescription)
            }
            let packageURL = extractionDirectory.appendingPathComponent(
                manifest.packageDirectoryName,
                isDirectory: true
            )
            guard fileManager.fileExists(atPath: packageURL.path) else {
                throw ModelDownloaderError.extractionFailed(
                    "Archive did not contain \(manifest.packageDirectoryName)."
                )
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
            let destination = Self.compiledModelURL(in: modelsRootDirectory, manifest: manifest)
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
            setState(.ready(compiledURL: destination))
            return destination
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            setState(.failed(message))
            throw error
        }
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
