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
    /// Tier whose package download/compile is currently in flight (`nil` when idle or during
    /// non-tier work such as the compact live model or FOV head install).
    private(set) var downloadingTier: DepthPro2ModelTier?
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
    /// `true` when the dedicated compact `depthpro2-s-compact_w4.mlmodelc` slot is installed.
    private(set) var isCompactLiveModelInstalled = false
    /// Editable HTTPS URL for the Compact Live Model (persisted in UserDefaults).
    var compactModelURLString: String = LiveDepthExperimentSettings.loadCompactModelURL()
    private(set) var isInstallingCompact = false
    private(set) var compactDownloadProgress: Double?
    private(set) var liveDepthBlockedMode: LiveDepthApproach?
    private(set) var liveDepthBlockedReason: LiveDepthBlockReason?
    private(set) var pendingLiveDepthActivation: LiveDepthApproach?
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
        self.activeResolutionLabel = Self.resolvedResolutionLabel(
            tier: recommended,
            qualityMode: .standard,
            preference: .auto,
            physicalMemoryBytes: physicalMemoryBytes
        )
        self.exportResolutionLabel = Self.resolvedResolutionLabel(
            tier: recommended,
            qualityMode: .ultraExport,
            preference: .auto,
            physicalMemoryBytes: physicalMemoryBytes
        )
    }

    /// Bucket the estimator will actually resolve on this device right now — including the live
    /// available-memory step-down (not just the static physical-RAM budget).
    private static func resolvedFunction(
        tier: DepthPro2ModelTier,
        qualityMode: DepthPro2QualityMode,
        preference: DepthPro2ResolutionPreference,
        physicalMemoryBytes: UInt64
    ) -> DepthPro2ResolutionFunction {
        let memory = MemoryBudgetMonitor.current()
        return DepthPro2TierPolicy.resolvedFunction(
            tier: tier,
            qualityMode: qualityMode,
            preference: preference,
            physicalMemoryBytes: physicalMemoryBytes,
            availableBytes: memory.availableBytes,
            memoryTier: memory.tier
        )
    }

    /// Label for `resolvedFunction(...)`.
    private static func resolvedResolutionLabel(
        tier: DepthPro2ModelTier,
        qualityMode: DepthPro2QualityMode,
        preference: DepthPro2ResolutionPreference,
        physicalMemoryBytes: UInt64
    ) -> String {
        resolvedFunction(
            tier: tier,
            qualityMode: qualityMode,
            preference: preference,
            physicalMemoryBytes: physicalMemoryBytes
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

    /// Friendly tier name used by the Settings checklist and engine status copy.
    private func friendlyTierName(_ tier: DepthPro2ModelTier) -> String {
        switch tier {
        case .s: "Light"
        case .b: "Pro"
        case .l: "Ultra"
        case .h: "Max"
        }
    }

    /// `Pro ready`, `Downloading 42%`, `Verifying model`, `Preparing model`, …
    var statusTitle: String {
        switch assetState {
        case .notInstalled:
            if let fallback = fallbackInstalledTier {
                return "\(friendlyTierName(selectedTier)) not installed · \(friendlyTierName(fallback)) active"
            }
            return "Depth engine not installed"
        case .downloading(let progress):
            return "Downloading \(Self.percentText(progress))"
        case .verifying:
            return "Verifying model"
        case .compiling:
            return "Preparing model"
        case .ready:
            return "\(friendlyTierName(selectedTier)) depth engine ready"
        case .failed:
            return "Install failed"
        }
    }

    /// Active tier + preview resolution + backend (`S · 640×360 · GPU`) shown on the runtime card.
    var runtimePlanSummary: String {
        let memory = MemoryBudgetMonitor.current()
        let plannedFunction = DepthPro2TierPolicy.resolvedFunction(
            tier: selectedTier,
            qualityMode: .standard,
            preference: selectedResolutionPreference,
            physicalMemoryBytes: physicalMemoryBytes,
            availableBytes: memory.availableBytes,
            memoryTier: memory.tier
        )
        return depthRuntime.summary(fallbackTier: selectedTier, fallbackFunction: plannedFunction)
    }

    /// Self-test summary line shown in the Advanced engine card after a successful run.
    var selfTestSummary: String? {
        selfTestResult?.summary
    }

    /// `true` when an `MLModel` is reported resident and can be unloaded without deleting weights.
    var canUnloadModelFromRAM: Bool {
        depthRuntime.loadState.isResident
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
                    self.applyRuntimeSnapshot(snapshot)
                }
            }
        }
        _ = await downloader.refreshActiveTierState()
        installedTiers = await downloader.installedTiers()
        isFOVModelInstalled = await downloader.isFOVModelInstalled()
        isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
        refreshResolutionLabel()
        applyRuntimeSnapshot(await estimator.runtimeSnapshot())
    }

    // MARK: - Live View Depth Experiment Lab (strict no-fallback)

    /// `true` when the compact model URL field holds a syntactically valid HTTPS URL.
    var isCompactModelURLValid: Bool {
        compactModelURLValidationMessage == nil
    }

    var compactModelURLValidationMessage: String? {
        let trimmed = compactModelURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Enter an https:// .zip URL for the Compact Live Model."
        }
        guard let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else {
            return "URL must be a valid https:// address."
        }
        guard url.pathExtension.lowercased() == "zip" else {
            return "URL must point to a .zip archive."
        }
        return nil
    }

    /// Persists the compact live model URL in UserDefaults.
    func saveCompactModelURL() {
        LiveDepthExperimentSettings.saveCompactModelURL(compactModelURLString)
    }

    /// Requests a Live View Depth approach through the strict no-fallback policy. The coordinator
    /// never activates a substitute model/source; missing models record a prompt reason here and
    /// show the exact alert text in Settings.
    func requestLiveDepthMode(_ approach: LiveDepthApproach) async {
        installedTiers = await downloader.installedTiers()
        isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
        isFOVModelInstalled = await downloader.isFOVModelInstalled()
        let coordinator = LiveDepthCoordinator.shared
        let decision = coordinator.requestMode(
            approach,
            isSInstalled: installedTiers.contains(.s),
            isCompactInstalled: isCompactLiveModelInstalled,
            hardwareDeviceAvailable: CameraActor.hardwareDepthDeviceAvailable(),
            hardwareFormatCompatible: coordinator.hardwareFormatCompatible
        )
        switch decision {
        case .blocked(let blockedApproach, let reason):
            lastError = nil
            if reason.isHUDNoticeOnly {
                liveDepthBlockedMode = nil
                liveDepthBlockedReason = nil
                pendingLiveDepthActivation = nil
            } else {
                liveDepthBlockedMode = blockedApproach
                liveDepthBlockedReason = reason
                pendingLiveDepthActivation = blockedApproach
            }
        case .activate, .off:
            liveDepthBlockedMode = nil
            liveDepthBlockedReason = nil
            pendingLiveDepthActivation = nil
        }
    }

    /// Dismisses the blocked prompt presentation while preserving the pending activation so the
    /// alert's Download / Import action can complete and activate the requested approach.
    func dismissLiveDepthBlockedPromptPresentation() {
        liveDepthBlockedMode = nil
        liveDepthBlockedReason = nil
        LiveDepthCoordinator.shared.dismissBlockedPrompt()
    }

    /// Cancel on the blocked prompt: dismisses the alert and reverts the pending selection.
    func cancelLiveDepthBlockedPrompt() {
        liveDepthBlockedMode = nil
        liveDepthBlockedReason = nil
        pendingLiveDepthActivation = nil
        LiveDepthCoordinator.shared.dismissBlockedPrompt()
    }

    /// "Download Depth Pro 2 S" on the Approach 1 blocked alert (activates Approach 1 on success).
    func downloadPendingLiveDepthModel() async {
        guard let approach = pendingLiveDepthActivation else { return }
        switch approach {
        case .depthPro2S:
            liveDepthBlockedMode = nil
            liveDepthBlockedReason = nil
            await downloadStockSForLiveDepth()
        case .compactDepthPro2S:
            liveDepthBlockedMode = nil
            liveDepthBlockedReason = nil
            await downloadCompactLiveModelFromURL()
        case .hardwareDepth, .off:
            cancelLiveDepthBlockedPrompt()
        }
    }

    /// Downloads stock `depthpro2-s_w4.mlpackage` into its compiled slot for Approach 1 without
    /// changing the user's persisted Edit/Export active tier (e.g. B/L/H+ stays selected).
    private func downloadStockSForLiveDepth() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        downloadingTier = .s
        defer { downloadingTier = nil }
        let previousTier = await downloader.currentTier()
        do {
            _ = try await downloader.installFromHuggingFace(tier: .s)
            if previousTier != .s {
                _ = await downloader.selectTier(previousTier)
            }
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            infoMessage = "Installed the Light depth engine for AI Depth. The active Depth Engine stays \(friendlyTierName(previousTier))."
            if installedTiers.contains(.s), pendingLiveDepthActivation == .depthPro2S {
                pendingLiveDepthActivation = nil
                await requestLiveDepthMode(.depthPro2S)
            }
        } catch {
            let message = Self.friendlyErrorMessage(error)
            lastError = message
            installedTiers = await downloader.installedTiers()
        }
    }

    /// Downloads the compact live model from the persisted HTTPS URL into its dedicated slot.
    func downloadCompactLiveModelFromURL() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        let trimmed = compactModelURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        LiveDepthExperimentSettings.saveCompactModelURL(trimmed)
        if let validation = compactModelURLValidationMessage {
            lastError = validation
            return
        }
        isInstallingCompact = true
        compactDownloadProgress = 0
        defer {
            isInstallingCompact = false
            compactDownloadProgress = nil
        }
        do {
            _ = try await downloader.installCompactLiveModel(downloadURLString: trimmed)
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            infoMessage = "Installed the Compact Live Model for AI Fast."
            if pendingLiveDepthActivation == .compactDepthPro2S {
                pendingLiveDepthActivation = nil
                await requestLiveDepthMode(.compactDepthPro2S)
            }
        } catch {
            let message = Self.friendlyErrorMessage(error)
            lastError = message
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
        }
    }

    /// Imports a local `.zip` / `.mlpackage` / `.mlmodelc` from Files into the compact live slot,
    /// then activates Approach 2 when the import came from the blocked Approach 2 prompt.
    func importCompactLiveModel(_ url: URL) async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        isInstallingCompact = true
        compactDownloadProgress = nil
        defer { isInstallingCompact = false }
        do {
            _ = try await downloader.installCompactLiveModelFromLocalFile(url)
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            infoMessage = "Imported the Compact Live Model for AI Fast."
            if pendingLiveDepthActivation == .compactDepthPro2S {
                pendingLiveDepthActivation = nil
                await requestLiveDepthMode(.compactDepthPro2S)
            }
        } catch {
            let message = Self.friendlyErrorMessage(error)
            lastError = message
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
        }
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
            applyRuntimeSnapshot(await estimator.runtimeSnapshot())
        } catch {
            let message = Self.friendlyErrorMessage(error)
            selfTestErrorMessage = message
            applyRuntimeSnapshot(await estimator.runtimeSnapshot())
        }
    }

    /// Drops the resident `MLModel` from RAM without deleting downloaded weights from disk.
    func unloadModelFromRAM() async {
        await estimator.unloadModel()
        applyRuntimeSnapshot(await estimator.runtimeSnapshot())
        selfTestResult = nil
        infoMessage = "Model unloaded from memory. It reloads automatically when needed."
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
        downloadingTier = tier
        defer { downloadingTier = nil }
        do {
            _ = try await downloader.installFromHuggingFace(tier: tier)
            infoMessage = "Installed the \(friendlyTierName(tier)) depth engine."
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            if pendingLiveDepthActivation == .depthPro2S, installedTiers.contains(.s) {
                pendingLiveDepthActivation = nil
                await requestLiveDepthMode(.depthPro2S)
            }
        } catch {
            let message = Self.friendlyErrorMessage(error)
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
            infoMessage = "Installed Perspective Calibration."
        } catch {
            let message = Self.friendlyErrorMessage(error)
            lastError = message
            if !isBusy {
                assetState = .failed(message)
            }
        }
    }

    /// Validates the edited fields, saves them, and runs the URL download → optional SHA-256
    /// verification → unzip → CoreML compile → install pipeline for the selected tier.
    func download() async {
        guard !isBusy else { return }
        lastError = nil
        infoMessage = nil
        let tier = selectedTier
        downloadingTier = tier
        defer { downloadingTier = nil }
        let settings = ModelInstallerSettings(downloadURLString: downloadURLString, sha256Hex: sha256Hex)
        do {
            _ = try ModelManifest.depthPro2(
                downloadURLString: settings.downloadURLString,
                sha256Hex: settings.sha256Hex,
                tier: tier
            )
            await downloader.saveInstallerSettings(settings)
            _ = try await downloader.installFromSettings(settings, tier: tier)
            infoMessage = "Installed the \(friendlyTierName(tier)) depth engine."
            installedTiers = await downloader.installedTiers()
        } catch {
            let message = Self.friendlyErrorMessage(error)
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
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            if url.lastPathComponent.lowercased().contains("depthpro2-fov") {
                infoMessage = "Imported Perspective Calibration."
            } else {
                infoMessage = "Imported the \(friendlyTierName(selectedTier)) depth engine."
            }
        } catch {
            let message = Self.friendlyErrorMessage(error)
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
            applyRuntimeSnapshot(await estimator.runtimeSnapshot())
            installedTiers = await downloader.installedTiers()
            isFOVModelInstalled = await downloader.isFOVModelInstalled()
            isCompactLiveModelInstalled = await downloader.isCompactLiveModelInstalled()
            pendingLiveDepthActivation = nil
            liveDepthBlockedMode = nil
            liveDepthBlockedReason = nil
            let coordinator = LiveDepthCoordinator.shared
            if coordinator.mode != .off {
                _ = coordinator.requestMode(
                    .off,
                    isSInstalled: false,
                    isCompactInstalled: false,
                    hardwareDeviceAvailable: CameraActor.hardwareDepthDeviceAvailable(),
                    hardwareFormatCompatible: true
                )
            }
            infoMessage = "Downloaded models removed."
        } catch {
            lastError = Self.friendlyErrorMessage(error)
        }
    }

    func clearMessages() {
        lastError = nil
        infoMessage = nil
    }

    /// Short label for the resolution function the estimator runs for Interactive Preview on the
    /// given tier (honours the persisted Depth Resolution picker and available-memory fit).
    func resolutionLabel(for tier: DepthPro2ModelTier) -> String {
        Self.resolvedResolutionLabel(
            tier: tier,
            qualityMode: .standard,
            preference: selectedResolutionPreference,
            physicalMemoryBytes: physicalMemoryBytes
        )
    }

    // MARK: - Private

    private func refreshResolutionLabel() {
        activeResolutionLabel = Self.resolvedResolutionLabel(
            tier: selectedTier,
            qualityMode: .standard,
            preference: selectedResolutionPreference,
            physicalMemoryBytes: physicalMemoryBytes
        )
        exportResolutionLabel = Self.resolvedResolutionLabel(
            tier: selectedTier,
            qualityMode: .ultraExport,
            preference: selectedResolutionPreference,
            physicalMemoryBytes: physicalMemoryBytes
        )
    }

    /// Applies one runtime snapshot and keeps the Settings header's buckets synced to the
    /// bucket the estimator actually resolved (including a live available-memory step-down).
    private func applyRuntimeSnapshot(_ snapshot: DepthEngineRuntimeSnapshot) {
        depthRuntime = snapshot
        refreshResolutionLabel()
        if let function = snapshot.loadState.function,
           let tier = snapshot.loadState.tier,
           tier == selectedTier {
            // Only reflect a true runtime step-down on the PREVIEW/TARGET header. Never let an
            // export-resolution pass (e.g. 854×480 after a 640×360 preview) promote PREVIEW.
            let resolvedPreview = Self.resolvedFunction(
                tier: selectedTier,
                qualityMode: .standard,
                preference: selectedResolutionPreference,
                physicalMemoryBytes: physicalMemoryBytes
            )
            if function.resolutionRank < resolvedPreview.resolutionRank {
                activeResolutionLabel = function.label
            }
        }
    }

    private func apply(_ state: ModelAssetState) {
        switch state {
        case .failed(let message):
            let friendly = Self.friendlyMessage(message)
            assetState = .failed(friendly)
            lastError = friendly
            if isInstallingCompact { compactDownloadProgress = nil }
        case .ready:
            assetState = state
            lastError = nil
            if isInstallingCompact { compactDownloadProgress = 1.0 }
        case .downloading(let progress):
            assetState = state
            if isInstallingCompact { compactDownloadProgress = min(max(progress, 0), 1) }
        case .verifying, .compiling:
            assetState = state
            if isInstallingCompact { compactDownloadProgress = 1.0 }
        case .notInstalled:
            assetState = state
        }
    }

    /// Keeps user-facing Settings banners free of developer jargon while preserving the real
    /// failure reason (only copy is rewritten; download/install behavior is unchanged).
    private static func friendlyErrorMessage(_ error: Error) -> String {
        let raw = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return friendlyMessage(raw)
    }

    private static func friendlyMessage(_ raw: String) -> String {
        var text = raw
        let replacements: [(String, String)] = [
            ("Invalid model manifest: Choose a Depth Pro 2 .zip archive or .mlpackage bundle.",
             "Choose a supported model .zip archive or model file."),
            ("The .mlpackage bundle is missing its Manifest.json.",
             "This model file is incomplete."),
            ("The .mlmodelc bundle is not a compiled CoreML model.",
             "This model file isn't compatible."),
            ("CoreML compilation failed:", "Couldn't prepare the model:"),
            ("Invalid model manifest:", "Couldn't use this file:"),
            ("Model download failed:", "Download failed:"),
            ("Hugging Face tree request failed:", "Model catalog request failed:"),
            ("Unreadable Hugging Face tree response.", "Couldn't read the model catalog."),
            ("The Hugging Face tree listed no package files.", "The model catalog returned no files."),
            ("Hugging Face tree", "model catalog"),
            ("apple/DepthPro2-coreml", "the model catalog"),
            ("Hugging Face", "the model catalog"),
            ("CPU+GPU", "GPU"),
            ("MLState", "model state"),
            ("res_640x360", "640×360"),
            ("AVCaptureDepthDataOutput", "hardware depth"),
            ("Jetsam/OOM", "memory pressure"),
            ("Application Support/CineGlass/Models/DepthPro2", "on-device storage"),
            ("Application Support/Models/DepthPro2", "on-device storage"),
            ("Optical23", "optical pipeline"),
            ("Approach 1", "AI Depth"),
            ("Approach 2", "AI Fast"),
            ("Approach 3", "LiDAR"),
            ("Strict no-fallback", "Strict activation"),
            ("strict no-fallback", "strict activation"),
            (".mlpackage", " model file"),
            (".mlmodelc", " model file"),
            ("Manifest.json", "model metadata"),
            ("CoreML", "model")
        ]
        for (needle, replacement) in replacements {
            text = text.replacingOccurrences(of: needle, with: replacement, options: [.caseInsensitive])
        }
        return text
    }

    private static func percentText(_ progress: Double) -> String {
        let clamped = min(max(progress.isFinite ? progress : 0, 0), 1)
        return "\(Int((clamped * 100).rounded()))%"
    }
}
