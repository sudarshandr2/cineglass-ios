import Foundation
import Observation

/// MainActor view model for the Stage 7 Model Installer sheet and the Darkroom's Depth Pro 2
/// status indicator. Subscribes to `ModelDownloader.stateStream()` and mirrors each lifecycle
/// transition (download %, SHA-256 verification, CoreML compilation, ready, failure).
@MainActor
@Observable
final class ModelInstallerModel {
    static let shared = ModelInstallerModel()

    /// Latest lifecycle state published by the downloader actor.
    private(set) var assetState: ModelAssetState = .notInstalled
    /// Editable URL of the `.zip` archive (GitHub Release asset or custom mirror).
    var downloadURLString: String = ModelInstallerSettings.default.downloadURLString
    /// Editable optional SHA-256 digest (empty = skip verification).
    var sha256Hex: String = ""
    private(set) var lastError: String?
    private(set) var infoMessage: String?
    private(set) var hasStarted = false
    /// `true` when the values in the fields differ from what is persisted / last loaded.
    private(set) var hasUnsavedFieldEdits = false

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var hasLoadedFields = false
    private let downloader: ModelDownloader

    init(downloader: ModelDownloader = .shared) {
        self.downloader = downloader
    }

    deinit {
        streamTask?.cancel()
    }

    // MARK: - Derived display state

    var isReady: Bool { assetState.isReady }
    var isBusy: Bool { assetState.isBusy }
    var showsFallbackNotice: Bool { !assetState.isReady }

    /// `Depth Pro 2 Ready`, `Downloading 42%`, `Verifying SHA-256`, `Compiling CoreML`, …
    var statusTitle: String {
        switch assetState {
        case .notInstalled:
            "Not Installed · Using AVDepthData Fallback"
        case .downloading(let progress):
            "Downloading \(Self.percentText(progress))"
        case .verifying:
            "Verifying SHA-256"
        case .compiling:
            "Compiling CoreML"
        case .ready:
            "Depth Pro 2 Ready"
        case .failed:
            "Install Failed"
        }
    }

    var statusDetail: String {
        switch assetState {
        case .notInstalled:
            "Depth Pro 2 (depthpro2-s_w4, 51 MB) is optional. Without it CineGlass stays fully usable offline with native AVDepthData or a smooth metric-plane fallback."
        case .downloading:
            "Fetching depthpro2-s_w4.mlpackage from apple/DepthPro2-coreml on Hugging Face"
        case .verifying:
            "Hashing the downloaded files"
        case .compiling:
            "MLModel.compileModel · res_854x480"
        case .ready:
            "depthpro2-s_w4 · res_854x480 · fresh MLState per pass"
        case .failed(let message):
            message
        }
    }

    /// Short label for compact badges in the Darkroom top bar.
    var compactBadge: String {
        switch assetState {
        case .notInstalled: "FALLBACK"
        case .downloading: "MODEL ↓"
        case .verifying, .compiling: "MODEL …"
        case .ready: "DEPTH PRO 2"
        case .failed: "MODEL !"
        }
    }

    /// Progress bar fraction while downloading (whole pipeline for verifying / compiling).
    var progressFraction: Double? {
        switch assetState {
        case .downloading(let progress):
            min(max(progress, 0), 1)
        case .verifying, .compiling:
            1.0
        default:
            nil
        }
    }

    // MARK: - Lifecycle

    /// Loads persisted installer fields, subscribes to downloader state transitions, and re-checks
    /// the compiled model on disk.
    func start() async {
        if !hasStarted {
            hasStarted = true
            let settings = await downloader.loadInstallerSettings()
            if !hasLoadedFields {
                downloadURLString = settings.downloadURLString
                sha256Hex = settings.sha256Hex
                hasLoadedFields = true
                hasUnsavedFieldEdits = false
            }
            let stream = await downloader.stateStream()
            streamTask?.cancel()
            streamTask = Task { [weak self] in
                for await state in stream {
                    guard !Task.isCancelled, let self else { break }
                    self.apply(state)
                }
            }
        }
        _ = await downloader.refreshInstalledState()
    }

    // MARK: - Actions

    /// One-tap install straight from Apple's public `apple/DepthPro2-coreml` repository on
    /// Hugging Face: tree listing → package files → Git LFS SHA-256 check → CoreML compile.
    /// No archive mirror URL is involved, so there is no HTTP 404 path.
    func downloadFromHuggingFace() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            _ = try await downloader.installFromHuggingFace()
            infoMessage = "Installed depthpro2-s_w4 from Hugging Face. It is used for the next depth pass."
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// Persists the edited URL / SHA-256 fields without installing.
    func saveFields() async {
        let settings = ModelInstallerSettings(downloadURLString: downloadURLString, sha256Hex: sha256Hex)
        await downloader.saveInstallerSettings(settings)
        hasUnsavedFieldEdits = false
    }

    /// Validates the edited fields, saves them, and runs the URL download → optional SHA-256
    /// verification → unzip → CoreML compile → install pipeline.
    func download() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        let settings = ModelInstallerSettings(downloadURLString: downloadURLString, sha256Hex: sha256Hex)
        do {
            _ = try ModelManifest.depthPro2(
                downloadURLString: settings.downloadURLString,
                sha256Hex: settings.sha256Hex
            )
            await downloader.saveInstallerSettings(settings)
            hasUnsavedFieldEdits = false
            _ = try await downloader.installFromSettings(settings)
            infoMessage = "Installed depthpro2-s_w4. It is used for the next depth pass."
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// Imports a `.zip`, `.mlpackage`, or compiled `.mlmodelc` picked from the Files app
    /// (AirDrop / iCloud Drive / On My iPhone).
    func importFromFiles(_ url: URL) async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            _ = try await downloader.installFromLocalFile(url)
            infoMessage = "Imported, compiled, and installed the Depth Pro 2 bundle."
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
        }
    }

    /// Removes the compiled model to reclaim storage and resets state to `.notInstalled`.
    func removeModel() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            try await downloader.deleteInstalledModel()
            infoMessage = "Model removed. CineGlass is using the AVDepthData / metric-plane fallback."
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func markFieldsEdited() {
        hasUnsavedFieldEdits = true
    }

    func clearMessages() {
        lastError = nil
        infoMessage = nil
    }

    // MARK: - Private

    private func apply(_ state: ModelAssetState) {
        assetState = state
        switch state {
        case .failed(let message):
            lastError = message
        case .ready:
            lastError = nil
        case .notInstalled, .downloading, .verifying, .compiling:
            break
        }
    }

    private static func percentText(_ progress: Double) -> String {
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}
