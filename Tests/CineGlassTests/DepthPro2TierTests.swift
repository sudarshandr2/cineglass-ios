import CoreML
import Foundation
import Testing
@testable import CineGlass

/// Stage 9A.1 Depth Pro 2 stability tests: `.cpuAndGPU` backend, memory-safe iOS resolution
/// defaults (`640×360` preview / `854×480` single-pass export, L strictly capped to `640×360`,
/// never auto-selecting `res_1280x720` or multi-tile), persisted Depth Resolution picker,
/// live runtime telemetry, `unloadModel()` lifecycle, watchdog timeouts and fallback behavior.
@Suite("Stage 9A.1 Depth Pro 2 stability, memory-safe resolutions, telemetry & watchdog")
struct DepthPro2TierTests {
    private static let iphone17ProMaxRAM: UInt64 = 11_400_000_000
    private static let sixGBRAM: UInt64 = 6_000_000_000
    private static let eightGBRAM: UInt64 = 8_000_000_000
    private static let twelveGBRAM: UInt64 = 12_000_000_000
    private static let sixteenGBRAM: UInt64 = 16_000_000_000

    // MARK: - S / B / L official packages

    @Test("Depth Pro 2 S, B and L packages expose the official apple/DepthPro2-coreml tree URLs and sizes")
    func modelTierManifestURLs() throws {
        #expect(DepthPro2ModelTier.allCases.map(\.shortName) == ["S", "B", "L"])
        #expect(DepthPro2ModelTier.s.packageSizeMB == 51)
        #expect(DepthPro2ModelTier.b.packageSizeMB == 188)
        #expect(DepthPro2ModelTier.l.packageSizeMB == 891)
        #expect(DepthPro2ModelTier.s.displayName == "S · Fast")
        #expect(DepthPro2ModelTier.b.displayName == "B · Pro")
        #expect(DepthPro2ModelTier.l.displayName == "L · Ultra")
        #expect(DepthPro2ModelTier.s.recommendationLabel.contains("Recommended on iPhone"))
        #expect(DepthPro2ModelTier.b.recommendationLabel.contains("Pro Quality"))
        #expect(DepthPro2ModelTier.l.recommendationLabel.contains("Experimental"))
        #expect(DepthPro2ModelTier.s.highRAMWarning == nil)
        #expect(DepthPro2ModelTier.b.highRAMWarning == nil)
        let lWarning = try #require(DepthPro2ModelTier.l.highRAMWarning)
        #expect(lWarning.contains("High RAM"))
        #expect(lWarning.contains("4 GB"))
        #expect(lWarning.contains("640×360"))

        // S (kept 100% compatible with the existing pinned Stage 8 manifest URL).
        #expect(DepthPro2ModelTier.s.modelID == "depthpro2-s_w4")
        #expect(DepthPro2ModelTier.s.packageDirectoryName == "depthpro2-s_w4.mlpackage")
        #expect(DepthPro2ModelTier.s.huggingFaceTreeURLString == ModelManifest.depthPro2HFTreeURLString)
        #expect(DepthPro2ModelTier.s.huggingFaceTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-s_w4.mlpackage?recursive=true")

        // B (188 MB — Pro Quality, 10+ GB iPhones).
        #expect(DepthPro2ModelTier.b.modelID == "depthpro2-b_w4")
        #expect(DepthPro2ModelTier.b.packageDirectoryName == "depthpro2-b_w4.mlpackage")
        #expect(DepthPro2ModelTier.b.archiveFileName == "depthpro2-b_w4.mlpackage.zip")
        #expect(DepthPro2ModelTier.b.huggingFaceTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-b_w4.mlpackage?recursive=true")

        // L (891 MB — Experimental / High RAM ~4 GB+).
        #expect(DepthPro2ModelTier.l.modelID == "depthpro2-l_w4")
        #expect(DepthPro2ModelTier.l.packageDirectoryName == "depthpro2-l_w4.mlpackage")
        #expect(DepthPro2ModelTier.l.archiveFileName == "depthpro2-l_w4.mlpackage.zip")
        #expect(DepthPro2ModelTier.l.huggingFaceTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-l_w4.mlpackage?recursive=true")

        for tier in DepthPro2ModelTier.allCases {
            let url = try #require(tier.huggingFaceTreeURL)
            #expect(url.host == "huggingface.co")
            #expect(url.absoluteString.contains("apple/DepthPro2-coreml"))
            #expect(url.absoluteString.contains(tier.packageDirectoryName))
            #expect(url.absoluteString.hasSuffix("?recursive=true"))
            #expect(ModelManifest.huggingFaceTreeURL(for: tier) == tier.huggingFaceTreeURL)

            let manifest = ModelManifest.depthPro2(for: tier)
            #expect(manifest.modelID == tier.modelID)
            #expect(manifest.packageDirectoryName == tier.packageDirectoryName)
            #expect(manifest.archiveFileName == tier.archiveFileName)
            #expect(manifest.downloadURL == nil, "1-tap Hugging Face install needs no archive mirror")
            #expect(!manifest.hasPinnedDigest)
            #expect(manifest.hasValidDigestFormat)
            #expect(ModelDownloader.compiledModelURL(in: URL(fileURLWithPath: "/tmp/models"), manifest: manifest).lastPathComponent == "\(tier.modelID).mlmodelc")

            // Mirror URL manifests for the selected tier keep the tier's archive / package names.
            let mirror = try ModelManifest.depthPro2(
                downloadURLString: "https://example.com/\(tier.archiveFileName)",
                sha256Hex: nil,
                tier: tier
            )
            #expect(mirror.packageDirectoryName == tier.packageDirectoryName)
            #expect(mirror.archiveFileName == tier.archiveFileName)
            #expect(mirror.modelID == tier.modelID)
        }

        // Existing pinned S manifest is unchanged.
        #expect(ModelManifest.depthPro2.modelID == "depthpro2-s_w4")
        #expect(ModelManifest.depthPro2.packageDirectoryName == "depthpro2-s_w4.mlpackage")
        #expect(ModelManifest.depthPro2.archiveFileName == "depthpro2-s_w4.mlpackage.zip")
        #expect(ModelManifest.depthPro2HFRepositoryID == "apple/DepthPro2-coreml")
        #expect(ModelManifest.depthPro2DefaultDownloadURLString.isEmpty)

        // Tier detection from package names.
        #expect(DepthPro2ModelTier.from(modelID: "depthpro2-s_w4") == .s)
        #expect(DepthPro2ModelTier.from(modelID: "depthpro2-b_w4.mlpackage") == .b)
        #expect(DepthPro2ModelTier.from(modelID: "depthpro2-l_w4.mlpackage.zip") == .l)
        #expect(DepthPro2ModelTier.from(modelID: "/tmp/depthpro2-b_w4.mlmodelc") == .b)
        #expect(DepthPro2ModelTier.from(modelID: "some-other-model") == nil)
    }

    // MARK: - .cpuAndGPU backend (never .all on stateful w4 graphs)

    @Test("Every Depth Pro 2 configuration requests .cpuAndGPU with low-precision GPU accumulation")
    func computeUnitsCPUAndGPU() {
        let defaultConfig = DepthPro2CoreMLEstimator.makeConfiguration()
        #expect(defaultConfig.computeUnits == .cpuAndGPU)
        #expect(defaultConfig.allowLowPrecisionAccumulationOnGPU)
        #expect(defaultConfig.functionName == "res_854x480")

        let config640 = DepthPro2CoreMLEstimator.makeConfiguration(functionName: "res_640x360")
        #expect(config640.computeUnits == .cpuAndGPU)
        #expect(config640.allowLowPrecisionAccumulationOnGPU)
        #expect(config640.functionName == "res_640x360")

        let configNoFunction = DepthPro2CoreMLEstimator.makeConfiguration(functionName: nil)
        #expect(configNoFunction.computeUnits == .cpuAndGPU)
        #expect(configNoFunction.functionName == nil)

        // Package default function name stays res_854x480.
        #expect(DepthPro2CoreMLEstimator.modelFunctionName == "res_854x480")

        // Execution plans carry the .cpuAndGPU backend and never request `.all`.
        for tier in DepthPro2ModelTier.allCases {
            let plan = DepthPro2TierPolicy.executionPlan(tier: tier, forPhysicalMemoryBytes: Self.iphone17ProMaxRAM)
            #expect(plan.computeBackend == .cpuAndGPU)
            #expect(plan.computeUnitsAll == false)
            #expect(plan.isSinglePass)
            #expect(plan.tileGridSide == 1)
        }
        #expect(DepthPro2ComputeBackend.cpuAndGPU.shortLabel == "GPU")
        #expect(DepthPro2TierPolicy.backendLabel == "GPU")
    }

    // MARK: - Memory-safe iOS resolution defaults

    @Test("iOS resolution defaults are memory-safe: 640×360 preview, 854×480 single-pass export, L capped to 640×360")
    func memorySafeIOSDefaults() {
        let ramSizes: [UInt64] = [4_000_000_000, Self.sixGBRAM, Self.eightGBRAM, Self.iphone17ProMaxRAM, Self.twelveGBRAM, Self.sixteenGBRAM]

        // S and B: 640×360 Interactive Preview / 854×480 single-pass Full Export.
        for tier in [DepthPro2ModelTier.s, .b] {
            for bytes in ramSizes {
                let preview = DepthPro2TierPolicy.preferredFunction(
                    forPhysicalMemoryBytes: bytes,
                    tier: tier,
                    qualityMode: .standard,
                    memoryTier: .full3x3,
                    preference: .auto
                )
                let export = DepthPro2TierPolicy.preferredFunction(
                    forPhysicalMemoryBytes: bytes,
                    tier: tier,
                    qualityMode: .ultraExport,
                    memoryTier: .full3x3,
                    preference: .auto
                )
                #expect(preview == .res640x360, "\(tier) preview must be 640×360")
                #expect(export == .res854x480, "\(tier) export must be 854×480")
                let plan = DepthPro2TierPolicy.executionPlan(
                    tier: tier,
                    forPhysicalMemoryBytes: bytes,
                    qualityMode: .standard,
                    memoryTier: .full3x3,
                    preference: .auto
                )
                #expect(plan.function == .res640x360)
                #expect(plan.tileGridSide == 1, "never multi-tile on iOS")
                #expect(plan.computeBackend == .cpuAndGPU)
            }
        }

        // L: strictly capped to 640×360 single-pass in every mode, preference, and RAM class.
        for bytes in ramSizes {
            for mode in [DepthPro2QualityMode.standard, .ultraExport] {
                for preference in DepthPro2ResolutionPreference.allCases {
                    let function = DepthPro2TierPolicy.preferredFunction(
                        forPhysicalMemoryBytes: bytes,
                        tier: .l,
                        qualityMode: mode,
                        memoryTier: .full3x3,
                        preference: preference
                    )
                    #expect(function == .res640x360, "L must stay capped to 640×360")
                    let plan = DepthPro2TierPolicy.executionPlan(
                        tier: .l,
                        forPhysicalMemoryBytes: bytes,
                        qualityMode: mode,
                        memoryTier: .full3x3,
                        preference: preference
                    )
                    #expect(plan.function == .res640x360)
                    #expect(plan.tileGridSide == 1)
                }
            }
        }

        // No automatic plan ever selects res_1280x720 / res_1138x640 or multi-tile on iOS.
        for tier in DepthPro2ModelTier.allCases {
            for bytes in ramSizes {
                for mode in [DepthPro2QualityMode.standard, .ultraExport] {
                    let plan = DepthPro2TierPolicy.executionPlan(
                        tier: tier,
                        forPhysicalMemoryBytes: bytes,
                        qualityMode: mode,
                        memoryTier: .full3x3,
                        preference: .auto
                    )
                    #expect(plan.function != .res1280x720, "iOS must never auto-select 1280×720")
                    #expect(plan.function != .res1138x640, "iOS must never auto-select 1138×640")
                    #expect(plan.tileGridSide == 1, "iOS must never auto-select multi-tile")
                }
            }
        }

        // Persistent user picker options (explicit overrides, single-pass, capped at 896×512).
        #expect(DepthPro2ResolutionPreference.allCases.map(\.displayName) == [
            "Auto (Fast)", "640×360 (Fastest)", "854×480 (Balanced)", "896×512 (Sharp)"
        ])
        #expect(DepthPro2ResolutionFunction.res896x512.width == 896 && DepthPro2ResolutionFunction.res896x512.height == 512)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .s, qualityMode: .standard, preference: .res854x480) == .res854x480)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .b, qualityMode: .standard, preference: .res896x512) == .res896x512)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .s, qualityMode: .ultraExport, preference: .res896x512) == .res896x512)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .s, qualityMode: .standard, preference: .res640x360) == .res640x360)
        // L still strictly caps explicit picker overrides.
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .l, qualityMode: .standard, preference: .res896x512) == .res640x360)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .l, qualityMode: .ultraExport, preference: .res854x480) == .res640x360)

        // Memory-tier step-down under pressure.
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res896x512, memoryTier: .full3x3) == .res896x512)
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res896x512, memoryTier: .reduced2x2) == .res854x480)
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res854x480, memoryTier: .singlePass) == .res640x360)
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res854x480, memoryTier: .reduced2x2) == .res854x480)
        let pressure = DepthPro2TierPolicy.executionPlan(
            tier: .b,
            forPhysicalMemoryBytes: Self.iphone17ProMaxRAM,
            qualityMode: .ultraExport,
            memoryTier: .singlePass
        )
        #expect(pressure.function == .res640x360)
        #expect(pressure.tileGridSide == 1)

        // Recommended tier: S (51 MB) on every iPhone; B remains opt-in Pro Quality.
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM) == .s)
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.twelveGBRAM) == .s)
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.sixGBRAM) == .s)
        #expect(abs(DepthPro2TierPolicy.ramGB(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM) - 11.4) < 1e-9)

        // Function geometry & fallback order.
        #expect(DepthPro2ResolutionFunction.res1280x720.pixelCount == 1280 * 720)
        #expect(DepthPro2ResolutionFunction.res854x480.pixelCount == 854 * 480)
        let pixelRatio = Double(DepthPro2ResolutionFunction.res1280x720.pixelCount)
            / Double(DepthPro2ResolutionFunction.res854x480.pixelCount)
        #expect(pixelRatio > 2.2 && pixelRatio < 2.3, "1280×720 carries ~2.25× the pixels of 854×480")
        #expect(DepthPro2CoreMLEstimator.functionFallbackOrder(preferred: .res1280x720)
            == [.res1280x720, .res1138x640, .res896x512, .res854x480, .res640x360])
        #expect(DepthPro2CoreMLEstimator.functionFallbackOrder(preferred: .res854x480) == [.res854x480, .res640x360])
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(
            preferred: .res854x480,
            available: [.res896x512, .res854x480]
        ) == .res854x480)
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(
            preferred: .res896x512,
            available: [.res896x512, .res854x480]
        ) == .res896x512)
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(preferred: .res896x512, available: []) == nil)

        // Apple memory-table estimates.
        #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .s, function: .res854x480) == 1500)
        #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .s, function: .res1280x720) == 5000)
        #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .l, function: .res854x480) == 4000)
        #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .l, function: .res1280x720) == 18000)
        #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .s, function: .res640x360)
            < DepthPro2TierPolicy.residentMemoryEstimateMB(tier: .s, function: .res854x480))
        for tier in DepthPro2ModelTier.allCases {
            #expect(DepthPro2TierPolicy.residentMemoryEstimateMB(tier: tier, function: .res640x360) > 0)
        }
        #expect(DepthPro2TierPolicy.defaultResolutionSummary(tier: .s) == "Preview 640×360 · Export 854×480")
        #expect(DepthPro2TierPolicy.defaultResolutionSummary(tier: .l) == "640×360 single-pass")
    }

    // MARK: - ModelDownloader tier + resolution preference persistence

    @Test("ModelDownloader selects, persists and hot-swaps S / B / L plus the Depth Resolution picker")
    func modelDownloaderTierAndResolutionPersistence() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage9a1-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Fresh install on an 11.4 GB device → S recommended by default (51 MB), nothing installed.
        let downloader = ModelDownloader(modelsRootDirectory: root, physicalMemoryBytes: Self.iphone17ProMaxRAM)
        #expect(await downloader.currentTier() == .s)
        #expect(await downloader.currentState() == .notInstalled)
        #expect(await downloader.recommendedTier() == .s)
        #expect(await downloader.currentResolutionPreference() == .auto)
        #expect(await downloader.installedTiers().isEmpty)
        #expect(downloader.compiledModelURL(for: .s).lastPathComponent == "depthpro2-s_w4.mlmodelc")
        #expect(downloader.compiledModelURL(for: .b).lastPathComponent == "depthpro2-b_w4.mlmodelc")
        #expect(downloader.compiledModelURL(for: .l).lastPathComponent == "depthpro2-l_w4.mlmodelc")

        // Selecting L + a Depth Resolution preference persists both choices.
        #expect(await downloader.selectTier(.l) == .notInstalled)
        #expect(await downloader.currentTier() == .l)
        #expect(await downloader.selectResolutionPreference(.res854x480) == .res854x480)
        let reloaded = ModelDownloader(modelsRootDirectory: root, physicalMemoryBytes: Self.sixGBRAM)
        #expect(await reloaded.currentTier() == .l, "persisted selection wins over the RAM recommendation")
        #expect(await reloaded.currentResolutionPreference() == .res854x480)
        #expect(ModelDownloader.resolveInitialResolutionPreference(root: root) == .res854x480)

        // Simulate a compiled B package on disk: a 6 GB device with no saved selection picks the
        // installed B package and reports it ready.
        let secondRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage9a1-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: secondRoot) }
        let compiledB = secondRoot.appendingPathComponent("depthpro2-b_w4.mlmodelc", isDirectory: true)
        try FileManager.default.createDirectory(at: compiledB, withIntermediateDirectories: true)
        let sixGB = ModelDownloader(modelsRootDirectory: secondRoot, physicalMemoryBytes: Self.sixGBRAM)
        #expect(await sixGB.recommendedTier() == .s)
        #expect(await sixGB.currentTier() == .b)
        #expect(await sixGB.currentState() == .ready(compiledURL: compiledB))
        #expect(await sixGB.installedTiers() == [.b])
        #expect(await sixGB.selectTier(.s) == .notInstalled)
        #expect(await sixGB.selectTier(.b) == .ready(compiledURL: compiledB))

        // DepthPro2CoreMLEstimator resolves the same active package (hot-swap ready).
        let selection = DepthPro2CoreMLEstimator.resolveModelSelection(
            explicitModelURL: nil,
            root: secondRoot,
            physicalMemoryBytes: Self.sixGBRAM
        )
        #expect(selection?.tier == .b)
        #expect(selection?.compiledURL == compiledB)
        let explicit = DepthPro2CoreMLEstimator.resolveModelSelection(
            explicitModelURL: root.appendingPathComponent("depthpro2-l_w4.mlmodelc"),
            root: root,
            physicalMemoryBytes: Self.sixGBRAM
        )
        #expect(explicit?.tier == .l)

        // Deleting all installed models resets state to .notInstalled.
        try await sixGB.deleteAllInstalledModels()
        #expect(await sixGB.currentState() == .notInstalled)
        #expect(await sixGB.installedTiers().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: compiledB.path))

        // Missing package: estimator selection returns nil when nothing is installed and no explicit URL.
        let thirdRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage9a1-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: thirdRoot) }
        #expect(DepthPro2CoreMLEstimator.resolveModelSelection(
            explicitModelURL: nil,
            root: thirdRoot,
            physicalMemoryBytes: Self.sixGBRAM
        ) == nil)
        #expect(ModelDownloader.resolveInitialResolutionPreference(root: thirdRoot) == .auto)
    }

    // MARK: - Runtime telemetry, unload lifecycle & self-test

    @Test("Runtime snapshot summaries and Darkroom status copy are actionable")
    func runtimeSnapshotCopy() {
        var snapshot = DepthEngineRuntimeSnapshot()
        #expect(snapshot.loadState == .unloaded)
        #expect(snapshot.loadState.badgeTitle == "Unloaded")
        #expect(snapshot.loadState.isResident == false)
        #expect(snapshot.compactStatusText == "Fallback")
        #expect(snapshot.lastLoadTimeText == "—")
        #expect(snapshot.lastInferenceTimeText == "—")
        #expect(snapshot.residentMemoryText == "—")

        snapshot.loadState = .loading(tier: .s, function: .res640x360)
        #expect(snapshot.loadState.badgeTitle == "Loading…")
        #expect(snapshot.compactStatusText == "Depth Pro 2 S · Running…")
        #expect(snapshot.summary(fallbackTier: .b, fallbackFunction: .res854x480) == "S · 640×360 · GPU")

        snapshot.loadState = .inferring(tier: .b, function: .res854x480, step: "Global baseline")
        #expect(snapshot.loadState.badgeTitle == "Inferring…")
        #expect(snapshot.loadState.isResident)
        #expect(snapshot.compactStatusText == "Depth Pro 2 B · Running…")

        snapshot.loadState = .loaded(tier: .s, function: .res854x480, loadMs: 412)
        snapshot.lastLoadMs = 412.4
        snapshot.lastInferenceMs = 410.2
        snapshot.lastDepthSource = .depthPro2Global
        snapshot.lastOutputResolution = "1536×1024"
        snapshot.residentMemoryEstimateMB = 1500
        #expect(snapshot.loadState.badgeTitle == "Loaded in RAM")
        #expect(snapshot.compactStatusText == "Depth Pro 2 S · 410 ms")
        #expect(snapshot.lastLoadTimeText == "412 ms")
        #expect(snapshot.lastInferenceTimeText == "410 ms")
        #expect(snapshot.residentMemoryText == "~1500 MB")
        #expect(snapshot.summary(fallbackTier: .b, fallbackFunction: .res640x360) == "S · 854×480 · GPU")

        snapshot.loadState = .failed(DepthPro2CoreMLEstimator.timeoutFallbackMessage)
        snapshot.lastDepthSource = .avDepthData
        #expect(snapshot.loadState.badgeTitle == "Failed")
        #expect(snapshot.compactStatusText == "AVDepthData")
        snapshot.lastDepthSource = .heuristicFallback
        #expect(snapshot.compactStatusText == "Fallback")

        // Self-test copy format.
        let result = DepthEngineSelfTestResult(
            tier: .s,
            function: .res640x360,
            loadMs: 412.2,
            inferenceMs: 680.4,
            minDepthMeters: 0.62,
            maxDepthMeters: 11.4,
            residentMemoryEstimateMB: 1050
        )
        #expect(result.summary == "Load: 412 ms · Inference: 680 ms · Depth range: 0.62–11.40 m")
    }

    @Test("Estimator falls back cleanly without a model, tracks runtime telemetry, and unloadModel resets state")
    func estimatorRuntimeAndUnloadLifecycle() async throws {
        let missingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-missing-\(UUID().uuidString).mlmodelc")
        let estimator = DepthPro2CoreMLEstimator(modelURL: missingURL)

        // Idle state begins unloaded.
        #expect(await estimator.runtimeSnapshot().loadState == .unloaded)
        #expect(await estimator.runtimeSnapshot().residentMemoryEstimateMB == nil)
        #expect(await estimator.isModelAvailable == false)

        // A self-test without an installed model throws the exact error and records `.failed`.
        do {
            _ = try await estimator.runSelfTest()
            Issue.record("Expected modelUnavailable from self-test without an installed model")
        } catch let error as DepthEstimationError {
            #expect(error == .modelUnavailable)
        }
        let failedSnapshot = await estimator.runtimeSnapshot()
        if case .failed(let message) = failedSnapshot.loadState {
            #expect(message == DepthPro2CoreMLEstimator.failureFallbackMessage)
        } else {
            Issue.record("Expected failed runtime state after missing-model self-test, got \(failedSnapshot.loadState)")
        }

        // Inference falls back to NativeDepthFallback and publishes source + resolution + ms.
        let input = DepthEstimationInput(width: 12, height: 8, rgbLinear: [Float](repeating: 0.18, count: 12 * 8 * 3), exifFocalLength35mm: 28)
        let map = try await estimator.estimateMetricDepth(for: input, qualityMode: .standard)
        #expect(map.source == .heuristicFallback)
        #expect(map.width == 12 && map.height == 8)
        let fallbackSnapshot = await estimator.runtimeSnapshot()
        #expect(fallbackSnapshot.lastDepthSource == .heuristicFallback)
        #expect(fallbackSnapshot.lastOutputResolution == "12×8")
        #expect(fallbackSnapshot.lastInferenceMs != nil)

        // unloadModel drops the cached model and resets runtime state to `.unloaded`.
        await estimator.unloadModel()
        let afterUnload = await estimator.runtimeSnapshot()
        #expect(afterUnload.loadState == .unloaded)
        #expect(afterUnload.residentMemoryEstimateMB == nil)
    }

    // MARK: - Watchdog timeout fallback behavior

    @Test("Watchdog budgets 15 s preview / 35 s export, times out slow work and maps to fallback copy")
    func watchdogTimeoutFallback() async {
        #expect(DepthInferenceWatchdog.timeoutSeconds(for: .standard) == 15)
        #expect(DepthInferenceWatchdog.timeoutSeconds(for: .ultraExport) == 35)
        #expect(DepthInferenceWatchdog.interactiveTimeoutSeconds == 15)
        #expect(DepthInferenceWatchdog.fullExportTimeoutSeconds == 35)

        // Fast operation returns its value.
        let value = try? await DepthInferenceWatchdog.run(timeoutSeconds: 1.0) {
            return 42
        }
        #expect(value == 42)

        // Slow operation exceeds the budget → `.timedOut`.
        do {
            _ = try await DepthInferenceWatchdog.run(timeoutSeconds: 0.03) {
                try await Task.sleep(for: .milliseconds(350))
                return 7
            }
            Issue.record("Expected watchdog timeout")
        } catch let error as DepthEstimationError {
            if case .timedOut = error {
                // Expected.
            } else {
                Issue.record("Expected .timedOut, got \(error)")
            }
        } catch {
            Issue.record("Expected DepthEstimationError.timedOut, got \(error)")
        }

        // Fallback status copy.
        #expect(DepthPro2CoreMLEstimator.timeoutFallbackMessage == "Depth Pro 2 timed out — using native depth")
        #expect(DepthPro2CoreMLEstimator.fallbackMessage(for: DepthEstimationError.timedOut(15))
            == "Depth Pro 2 timed out — using native depth")
        #expect(DepthPro2CoreMLEstimator.fallbackMessage(for: DepthEstimationError.modelUnavailable)
            == DepthPro2CoreMLEstimator.failureFallbackMessage)
        #expect(DepthPro2CoreMLEstimator.fallbackMessage(for: DepthEstimationError.noValidDepth)
            == "Depth Pro 2 unavailable — using native depth")

        // Synthetic self-test frame is deterministic and non-degenerate.
        let input = DepthPro2CoreMLEstimator.makeSelfTestInput()
        #expect(input.width == 320 && input.height == 240)
        #expect(input.rgbLinear?.count == 320 * 240 * 3)
        if let rgb = input.rgbLinear {
            #expect(rgb.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            let low = rgb.min() ?? 0
            let high = rgb.max() ?? 0
            #expect(high - low > 0.4, "synthetic frame must span enough luminance range")
        }
    }
}
