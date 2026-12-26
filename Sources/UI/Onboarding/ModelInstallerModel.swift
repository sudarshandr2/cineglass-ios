import Foundation
import Observation

/// MainActor view model for the Stage 9B-Fix-2 Model Installer sheet and the Darkroom's
/// Depth Pro 2 status indicator. Subscribes to `ModelDownloader.stateStream()` and the live
/// `DepthPro2CoreMLEstimator.runtimeStream()`, mirrors each lifecycle transition (download %,
/// SHA-256 verification, CoreML compilation, ready, failure) plus live engine load / inference
/// telemetry, and exposes the four official Apple packages (`S` recommended / `B` pro / `L`
/// experimental / `H+` max), the single shared `depthpro2-fov` head, the persisted Depth
/// Resolution picker (`Auto (Safe)` + 5 presets `640×360` … `1280×720`), and Speed Self-Test /
/// Unload-from-RAM controls.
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
    /// Tier recommended for this device's physical RAM (S — Recommended on iPhone).
    private(set) var recommendedTier: DepthPro2ModelTier = .s
    /// Persisted Depth Resolution picker choice (saved alongside the active tier).
    private(set) var selectedResolutionPreference: DepthPro2ResolutionPreference = .auto
    /// Tiers whose compiled `.mlmodelc` already exists on disk.
    private(set) var installedTiers: [DepthPro2ModelTier] = []
    /// `true` when the single shared `depthpro2-fov_512x896` head is compiled on disk.
    private(set) var isFOVModelInstalled = false
    /// Resolution function the estimator runs for Interactive Preview (`.standard`).
    private(set) var activeResolutionLabel: String = DepthPro2ResolutionFunction.res640x360.label
    /// Resolution function the estimator runs for Full Export (`.ultraExport`).
    private(set) var exportResolutionLabel: String = DepthPro2ResolutionFunction.res854x480.label
    /// Live Depth Pro 2 engine runtime snapshot (load state, ms, source, memory estimate).
    private(set) var depthRuntime: DepthEngineRuntimeSnapshot = .idle
    /// `true` while the one-shot Speed Self-Test is running inside the sheet.
    private(set) var isRunningSelfTest = false
    /// Exact self-test result (`Load: X ms · Inference: Y ms · Depth range: Z m`).
    private(set) var selfTestResult: DepthEngineSelfTestResult?
    /// Exact self-test failure text when the model isn't installed or inference throws.
    private(set) var selfTestErrorMessage: String?
    private(set) var lastError: String?
    private(set) var infoMessage: String?
    private(set) var hasStarted = false
    /// `true` when the values in the fields differ from what is persisted / last loaded.
    private(set) var hasUnsavedFieldEdits = false

    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var runtimeTask: Task<Void, Never>?
    @ObservationIgnored private var hasLoadedFields = false
    private let downloader: ModelDownloader
    private let estimator: DepthPro2CoreMLEstimator
    private let physicalMemoryBytes: UInt64

    init(
        downloader: ModelDownloader = .shared,
        estimator: DepthPro2CoreMLEstimator = .shared,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.downloader = downloader
        self.estimator = estimator
        self.physicalMemoryBytes = physicalMemoryBytes
        let recommended = DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
        self.recommendedTier = recommended
        self.selectedTier = recommended
        self.activeResolutionLabel = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: recommended,
            qualityMode: .standard
        ).label
        self.exportResolutionLabel = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: recommended,
            qualityMode: .ultraExport
        ).label
    }

    deinit {
        streamTask?.cancel()
        runtimeTask?.cancel()
    }

    // MARK: - Derived display state

    var isReady: Bool { assetState.isReady }
    var isBusy: Bool { assetState.isBusy }

    /// Installed package the estimator falls back to when the selected tier (`L` / `H+`) has not
    /// been downloaded yet. `nil` when the selected tier itself is installed or nothing is on disk.
    var fallbackInstalledTier: DepthPro2ModelTier? {
        guard !installedTiers.contains(selectedTier) else { return nil }
        if installedTiers.contains(recommendedTier) { return recommendedTier }
        return installedTiers.first
    }

    /// `Depth Pro 2 B Ready`, `Downloading 42%`, `Verifying SHA-256`, `Compiling CoreML`, …
    var statusTitle: String {
        switch assetState {
        case .notInstalled:
            if let fallback = fallbackInstalledTier {
                return "\(selectedTier.shortName) Not Installed · Using Installed \(fallback.shortName)"
            }
            return "Not Installed · Using AVDepthData Fallback"
        case .downloading(let progress):
            return "Downloading \(Self.percentText(progress))"
        case .verifying:
            return "Verifying SHA-256"
        case .compiling:
            return "Compiling CoreML"
        case .ready:
            return "Depth Pro 2 \(selectedTier.shortName) Ready"
        case .failed:
            return "Install Failed"
        }
    }

    var statusDetail: String {
        switch assetState {
        case .notInstalled:
            if let fallback = fallbackInstalledTier {
                return "\(selectedTier.packageDirectoryName) (\(selectedTier.packageSizeLabel)) is not installed yet. Depth inference automatically falls back to the installed \(fallback.packageDirectoryName) (\(fallback.packageSizeLabel)); download \(selectedTier.shortName) to switch."
            }
            return "Depth Pro 2 (\(selectedTier.packageDirectoryName), \(selectedTier.packageSizeLabel)) is optional. Without it CineGlass stays fully usable offline with native AVDepthData or a smooth metric-plane fallback."
        case .downloading:
            return "Fetching \(selectedTier.packageDirectoryName) from apple/DepthPro2-coreml on Hugging Face"
        case .verifying:
            return "Hashing the downloaded files"
        case .compiling:
            return "MLModel.compileModel · \(activeResolutionLabel) · CPU+GPU"
        case .ready:
            return "\(selectedTier.modelID) · \(activeResolutionLabel) preview / \(exportResolutionLabel) export · CPU+GPU · fresh MLState per pass"
        case .failed(let message):
            return message
        }
    }

    /// Active tier + preview resolution + backend (`S · 640×360 · GPU`) shown on the runtime card.
    var runtimePlanSummary: String {
        let memoryTier = MemoryBudgetMonitor.current().tier
        let plannedFunction = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: selectedTier,
            qualityMode: .standard,
            memoryTier: memoryTier,
            preference: selectedResolutionPreference
        )
        return depthRuntime.summary(fallbackTier: selectedTier, fallbackFunction: plannedFunction)
    }

    /// Live badge title (`Loaded in RAM` / `Unloaded` / `Loading…` / `Inferring…` / `Failed`).
    var runtimeBadgeTitle: String {
        depthRuntime.loadState.badgeTitle
    }

    /// Self-test summary line shown in amber after a successful run.
    var selfTestSummary: String? {
        selfTestResult?.summary
    }

    /// `true` when an `MLModel` is reported resident and can be unloaded without deleting weights.
    var canUnloadModelFromRAM: Bool {
        depthRuntime.loadState.isResident
    }

    /// Short label for compact badges in the Darkroom top bar.
    var compactBadge: String {
        switch assetState {
        case .notInstalled:
            if let fallback = fallbackInstalledTier {
                return "\(fallback.shortName) ACTIVE"
            }
            return "FALLBACK"
        case .downloading: return "MODEL ↓"
        case .verifying, .compiling: return "MODEL …"
        case .ready: return "DEPTH PRO 2"
        case .failed: return "MODEL !"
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
            selectedResolutionPreference = await downloader.currentResolutionPreference()
            refreshResolutionLabel()
            let stream = await downloader.stateStream()
            streamTask?.cancel()
            streamTask = Task { [weak self] in
                for await state in stream {
                    guard !Task.isCancelled, let self else { break }
                    self.apply(state)
                }
            }
            let runtimeStream = await estimator.runtimeStream()
            runtimeTask?.cancel()
            runtimeTask = Task { [weak self] in
                for await snapshot in runtimeStream {
                    guard !Task.isCancelled, let self else { break }
                    self.depthRuntime = snapshot
                }
            }
        }
        _ = await downloader.refreshActiveTierState()
        installedTiers = await downloader.installedTiers()
        isFOVModelInstalled = await downloader.isFOVModelInstalled()
        refreshResolutionLabel()
        depthRuntime = await estimator.runtimeSnapshot()
    }

    // MARK: - Tier & resolution selection

    /// Switches between the official `S` (51 MB, Recommended on iPhone), `B` (188 MB, Pro
    /// Quality), `L` (891 MB, Experimental) and `H+` (1.6 GB, Max Quality) packages. Installed
    /// tiers become `.ready` immediately; missing tiers show the download CTA for that exact
    /// package and the estimator falls back to the currently installed tier until downloaded.
    func selectTier(_ tier: DepthPro2ModelTier) async {
        guard !isBusy, tier != selectedTier else { return }
        selectedTier = tier
        lastError = nil
        infoMessage = nil
        refreshResolutionLabel()
        assetState = await downloader.selectTier(tier)
        installedTiers = await downloader.installedTiers()
        isFOVModelInstalled = await downloader.isFOVModelInstalled()
    }

    /// Persists the Depth Resolution picker (`Auto (Safe)` plus the five presets `640×360` /
    /// `854×480` / `896×512` / `1138×640` / `1280×720`) alongside the active tier and updates the
    /// preview / export labels.
    func selectResolutionPreference(_ preference: DepthPro2ResolutionPreference) async {
        guard preference != selectedResolutionPreference else { return }
        selectedResolutionPreference = preference
        refreshResolutionLabel()
        _ = await downloader.selectResolutionPreference(preference)
    }

    /// Runs one synthetic frame through the installed model and records the exact
    /// `Load: X ms · Inference: Y ms · Depth range: Z m` (or the exact failure reason).
    func runSpeedSelfTest() async {
        guard !isRunningSelfTest else { return }
        isRunningSelfTest = true
        selfTestResult = nil
        selfTestErrorMessage = nil
        defer { isRunningSelfTest = false }
        do {
            let result = try await estimator.runSelfTest()
            selfTestResult = result
            depthRuntime = await estimator.runtimeSnapshot()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            selfTestErrorMessage = message
            depthRuntime = await estimator.runtimeSnapshot()
        }
    }

    /// Drops the resident `MLModel` from RAM without deleting downloaded weights from disk.
    func unloadModelFromRAM() async {
        await estimator.unloadModel()
        depthRuntime = await estimator.runtimeSnapshot()
        selfTestResult = nil
        infoMessage = "Depth Pro 2 unloaded from RAM. Weights stay on disk and reload lazily next time."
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
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// One-tap install of the single shared `depthpro2-fov_512x896` field-of-view head (91 MB).
    /// One copy powers every depth tier; it is never duplicated inside S / B / L / H+.
    func downloadFOVFromHuggingFace() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        do {
            _ = try await downloader.installFOVFromHuggingFace()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            infoMessage = "Installed shared \(DepthPro2FOVModel.shared.packageDirectoryName). Reused across S / B / L / H+."
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// Title for the shared FOV head CTA.
    var fovDownloadButtonTitle: String {
        if isBusy {
            return statusTitle.uppercased()
        }
        let fov = DepthPro2FOVModel.shared
        if isFOVModelInstalled {
            return "REINSTALL SHARED FOV HEAD (\(fov.packageSizeLabel))"
        }
        return "DOWNLOAD SHARED FOV HEAD (\(fov.packageSizeLabel))"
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
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            if url.lastPathComponent.lowercased().contains("depthpro2-fov") {
                infoMessage = "Imported and compiled the shared \(DepthPro2FOVModel.shared.packageDirectoryName)."
            } else {
                infoMessage = "Imported, compiled, and installed \(selectedTier.packageDirectoryName)."
            }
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
            await estimator.unloadModel()
            depthRuntime = await estimator.runtimeSnapshot()
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            infoMessage = "Models removed. CineGlass is using the AVDepthData / metric-plane fallback."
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

    /// Short label for the resolution function the estimator runs for Interactive Preview on the
    /// given tier (honours the persisted Depth Resolution picker).
    func resolutionLabel(for tier: DepthPro2ModelTier) -> String {
        let memoryTier = MemoryBudgetMonitor.current().tier
        return DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: tier,
            qualityMode: .standard,
            memoryTier: memoryTier,
            preference: selectedResolutionPreference
        ).label
    }

    // MARK: - Private

    private func refreshResolutionLabel() {
        let memoryTier = MemoryBudgetMonitor.current().tier
        activeResolutionLabel = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: selectedTier,
            qualityMode: .standard,
            memoryTier: memoryTier,
            preference: selectedResolutionPreference
        ).label
        exportResolutionLabel = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: selectedTier,
            qualityMode: .ultraExport,
            memoryTier: memoryTier,
            preference: selectedResolutionPreference
        ).label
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
