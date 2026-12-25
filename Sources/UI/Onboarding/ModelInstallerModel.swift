import Foundation
import Observation

/// MainActor view model for the Stage 7/8/9A Model Installer sheet and the Darkroom's Depth Pro 2
/// status indicator. Subscribes to `ModelDownloader.stateStream()`, mirrors each lifecycle
/// transition (download %, SHA-256 verification, CoreML compilation, ready, failure), and exposes
/// the three official Apple packages (`S` fast / `B` pro recommended / `L` ultra) plus the active
/// resolution function selected by `DepthPro2TierPolicy`.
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
    /// Package tier currently selected in the installer (`S` / `B` / `L`).
    private(set) var selectedTier: DepthPro2ModelTier = .s
    /// Tier recommended for this device's physical RAM (B on 10+ GB, S otherwise).
    private(set) var recommendedTier: DepthPro2ModelTier = .s
    /// Tiers whose compiled `.mlmodelc` already exists on disk.
    private(set) var installedTiers: [DepthPro2ModelTier] = []
    /// Resolution function the estimator will run for the selected tier on this device.
    private(set) var activeResolutionLabel: String = DepthPro2ResolutionFunction.res854x480.label
    private(set) var lastError: String?
    private(set) var infoMessage: String?
    private(set) var hasStarted = false
    /// `true` when the values in the fields differ from what is persisted / last loaded.
    private(set) var hasUnsavedFieldEdits = false

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var hasLoadedFields = false
    private let downloader: ModelDownloader
    private let physicalMemoryBytes: UInt64

    init(
        downloader: ModelDownloader = .shared,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.downloader = downloader
        self.physicalMemoryBytes = physicalMemoryBytes
        let recommended = DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
        self.recommendedTier = recommended
        self.selectedTier = recommended
        self.activeResolutionLabel = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: recommended
        ).label
    }

    deinit {
        streamTask?.cancel()
    }

    // MARK: - Derived display state

    var isReady: Bool { assetState.isReady }
    var isBusy: Bool { assetState.isBusy }
    var showsFallbackNotice: Bool { !assetState.isReady }

    /// `Depth Pro 2 B Ready`, `Downloading 42%`, `Verifying SHA-256`, `Compiling CoreML`, …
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
            "Depth Pro 2 \(selectedTier.shortName) Ready"
        case .failed:
            "Install Failed"
        }
    }

    var statusDetail: String {
        switch assetState {
        case .notInstalled:
            "Depth Pro 2 (\(selectedTier.packageDirectoryName), \(selectedTier.packageSizeLabel)) is optional. Without it CineGlass stays fully usable offline with native AVDepthData or a smooth metric-plane fallback."
        case .downloading:
            "Fetching \(selectedTier.packageDirectoryName) from apple/DepthPro2-coreml on Hugging Face"
        case .verifying:
            "Hashing the downloaded files"
        case .compiling:
            "MLModel.compileModel · \(activeResolutionLabel)"
        case .ready:
            "\(selectedTier.modelID) · \(activeResolutionLabel) · ANE + GPU (.all) · fresh MLState per pass"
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

    /// `true` when the currently selected tier's compiled model exists on disk.
    var isSelectedTierInstalled: Bool {
        installedTiers.contains(selectedTier)
    }

    /// Primary button title (`Download B (188 MB)` / `Reinstall …` / progress title).
    var primaryButtonTitle: String {
        if isBusy {
            return statusTitle.uppercased()
        }
        let name = "Depth Pro 2 \(selectedTier.shortName)"
        if isSelectedTierInstalled {
            return "Reinstall \(name) (\(selectedTier.packageSizeLabel) · Apple CoreML)"
        }
        return "Download \(name) (\(selectedTier.packageSizeLabel) · Apple CoreML)"
    }

    // MARK: - Lifecycle

    /// Loads persisted installer fields, subscribes to downloader state transitions, restores the
    /// selected package tier, and refreshes which tiers are installed on disk.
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
            recommendedTier = await downloader.recommendedTier()
            selectedTier = await downloader.currentTier()
            refreshResolutionLabel()
            let stream = await downloader.stateStream()
            streamTask?.cancel()
            streamTask = Task { [weak self] in
                for await state in stream {
                    guard !Task.isCancelled, let self else { break }
                    self.apply(state)
                }
            }
        }
        _ = await downloader.refreshActiveTierState()
        installedTiers = await downloader.installedTiers()
        refreshResolutionLabel()
    }

    // MARK: - Tier selection

    /// Switches between the official `S` (51 MB), `B` (188 MB, Pro Recommended), and `L` (891 MB,
    /// Ultra) packages. Installed tiers become `.ready` immediately; missing tiers show the
    /// download CTA for that exact package.
    func selectTier(_ tier: DepthPro2ModelTier) async {
        guard !isBusy, tier != selectedTier else { return }
        selectedTier = tier
        lastError = nil
        infoMessage = nil
        refreshResolutionLabel()
        assetState = await downloader.selectTier(tier)
        installedTiers = await downloader.installedTiers()
    }

    // MARK: - Actions

    /// One-tap install straight from Apple's public `apple/DepthPro2-coreml` repository on
    /// Hugging Face for the selected package tier: tree listing → package files → Git LFS SHA-256
    /// check → CoreML compile.
    func downloadFromHuggingFace() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        let tier = selectedTier
        do {
            _ = try await downloader.installFromHuggingFace(tier: tier)
            infoMessage = "Installed \(tier.packageDirectoryName) from Hugging Face. It powers the next depth pass at \(activeResolutionLabel)."
            installedTiers = await downloader.installedTiers()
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
    /// verification → unzip → CoreML compile → install pipeline for the selected tier.
    func download() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        let tier = selectedTier
        let settings = ModelInstallerSettings(downloadURLString: downloadURLString, sha256Hex: sha256Hex)
        do {
            _ = try ModelManifest.depthPro2(
                downloadURLString: settings.downloadURLString,
                sha256Hex: settings.sha256Hex,
                tier: tier
            )
            await downloader.saveInstallerSettings(settings)
            hasUnsavedFieldEdits = false
            _ = try await downloader.installFromSettings(settings, tier: tier)
            infoMessage = "Installed \(tier.packageDirectoryName). It powers the next depth pass."
            installedTiers = await downloader.installedTiers()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// Imports a `.zip`, `.mlpackage`, or compiled `.mlmodelc` picked from the Files app.
    func importFromFiles(_ url: URL) async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            _ = try await downloader.installFromLocalFile(url)
            selectedTier = await downloader.currentTier()
            refreshResolutionLabel()
            installedTiers = await downloader.installedTiers()
            infoMessage = "Imported, compiled, and installed \(selectedTier.packageDirectoryName)."
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
        }
    }

    /// Removes every installed package (S / B / L) to reclaim storage and resets state.
    func removeModel() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            try await downloader.deleteAllInstalledModels()
            installedTiers = await downloader.installedTiers()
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

    /// Short label for the resolution function the estimator will run for the selected tier.
    func resolutionLabel(for tier: DepthPro2ModelTier) -> String {
        let memoryTier = MemoryBudgetMonitor.current().tier
        return DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: tier,
            qualityMode: .standard,
            memoryTier: memoryTier
        ).label
    }

    // MARK: - Private

    private func refreshResolutionLabel() {
        activeResolutionLabel = resolutionLabel(for: selectedTier)
    }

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
