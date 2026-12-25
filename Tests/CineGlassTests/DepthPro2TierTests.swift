import CoreML
import Foundation
import Testing
@testable import CineGlass

/// Stage 9A Depth Pro 2 upgrade tests: S / B / L Hugging Face manifests, `.all` compute units
/// (16-core Neural Engine + GPU), and high-resolution function selection (`res_1280x720` on the
/// 11.4 GB iPhone 17 Pro Max vs `res_854x480` on 6 GB iPhones).
@Suite("Stage 9A Depth Pro 2 tiers, ANE compute units & high-resolution functions")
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

        // S (kept 100% compatible with the existing pinned Stage 8 manifest URL).
        #expect(DepthPro2ModelTier.s.modelID == "depthpro2-s_w4")
        #expect(DepthPro2ModelTier.s.packageDirectoryName == "depthpro2-s_w4.mlpackage")
        #expect(DepthPro2ModelTier.s.huggingFaceTreeURLString == ModelManifest.depthPro2HFTreeURLString)
        #expect(DepthPro2ModelTier.s.huggingFaceTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-s_w4.mlpackage?recursive=true")

        // B (188 MB — Pro Recommended).
        #expect(DepthPro2ModelTier.b.modelID == "depthpro2-b_w4")
        #expect(DepthPro2ModelTier.b.packageDirectoryName == "depthpro2-b_w4.mlpackage")
        #expect(DepthPro2ModelTier.b.archiveFileName == "depthpro2-b_w4.mlpackage.zip")
        #expect(DepthPro2ModelTier.b.huggingFaceTreeURLString == "https://huggingface.co/api/models/apple/DepthPro2-coreml/tree/main/depthpro2-b_w4.mlpackage?recursive=true")

        // L (891 MB — Ultra).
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

    // MARK: - 16-core Neural Engine (.all compute units)

    @Test("Every Depth Pro 2 configuration requests .all compute units (ANE + GPU + CPU)")
    func computeUnitsAll() {
        #expect(DepthPro2CoreMLEstimator.makeConfiguration().computeUnits == .all)
        let config720 = DepthPro2CoreMLEstimator.makeConfiguration(functionName: "res_1280x720")
        #expect(config720.computeUnits == .all)
        #expect(config720.functionName == "res_1280x720")
        let configDefault = DepthPro2CoreMLEstimator.makeConfiguration(functionName: nil)
        #expect(configDefault.computeUnits == .all)
        #expect(configDefault.functionName == nil)
        #expect(configDefault.allowLowPrecisionAccumulationOnGPU)
        // The default function name stays the package default res_854x480.
        #expect(DepthPro2CoreMLEstimator.modelFunctionName == "res_854x480")
    }

    // MARK: - High-resolution function selection by RAM class / memory tier

    @Test("11.4 GB iPhone 17 Pro Max runs res_1280x720 single-pass; 6 GB iPhones fall back to res_854x480")
    func highResolutionFunctionSelection() {
        // --- iPhone 17 Pro Max (11.4 GB RAM) ----------------------------------------------------
        let planMax = DepthPro2TierPolicy.executionPlan(
            tier: .b,
            forPhysicalMemoryBytes: Self.iphone17ProMaxRAM
        )
        #expect(planMax.function == .res1280x720)
        #expect(planMax.function.functionName == "res_1280x720")
        #expect(planMax.function.width == 1280 && planMax.function.height == 720)
        #expect(planMax.tileGridSide == 1, "default plan is single-pass — no 3×3 tiling")
        #expect(planMax.isSinglePass)
        #expect(planMax.computeUnitsAll)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .b) == .res1280x720)
        // Same result for the S and L tier defaults on 11.4 GB (L is capped at res_1138x640).
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .s) == .res1280x720)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .l) == .res1138x640)

        // Ultra Export mode on 11.4 GB → res_1138x640 with 2×2 sequential tiles.
        let ultraPlan = DepthPro2TierPolicy.executionPlan(
            tier: .b,
            forPhysicalMemoryBytes: Self.iphone17ProMaxRAM,
            qualityMode: .ultraExport
        )
        #expect(ultraPlan.function == .res1138x640)
        #expect(ultraPlan.tileGridSide == 2)
        #expect(ultraPlan.function.width == 1138 && ultraPlan.function.height == 640)

        // --- 6 GB iPhones -----------------------------------------------------------------------
        let plan6 = DepthPro2TierPolicy.executionPlan(
            tier: .s,
            forPhysicalMemoryBytes: Self.sixGBRAM,
            memoryTier: .full3x3
        )
        #expect(plan6.function == .res854x480)
        #expect(plan6.function.functionName == "res_854x480")
        #expect(plan6.function.width == 854 && plan6.function.height == 480)
        #expect(plan6.tileGridSide == 2, "6 GB uses safe 2×2 tiling with the S model when memory allows")
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.sixGBRAM, tier: .s) == .res854x480)
        // A 6 GB device with the heavier B or L model never tiles (safer single-pass).
        #expect(DepthPro2TierPolicy.executionPlan(tier: .b, forPhysicalMemoryBytes: Self.sixGBRAM).tileGridSide == 1)
        #expect(DepthPro2TierPolicy.executionPlan(tier: .l, forPhysicalMemoryBytes: Self.sixGBRAM).tileGridSide == 1)
        // Under memory pressure on 6 GB → single-pass 854×480.
        let plan6Pressure = DepthPro2TierPolicy.executionPlan(
            tier: .s,
            forPhysicalMemoryBytes: Self.sixGBRAM,
            memoryTier: .singlePass
        )
        #expect(plan6Pressure.function == .res854x480)
        #expect(plan6Pressure.tileGridSide == 1)

        // --- 8 GB iPhones -----------------------------------------------------------------------
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.eightGBRAM, tier: .b) == .res896x512)
        #expect(DepthPro2TierPolicy.executionPlan(tier: .b, forPhysicalMemoryBytes: Self.eightGBRAM).tileGridSide == 1)
        #expect(DepthPro2TierPolicy.executionPlan(tier: .b, forPhysicalMemoryBytes: Self.eightGBRAM, qualityMode: .ultraExport).tileGridSide == 2)

        // --- L (Ultra) model memory cap -----------------------------------------------------------
        // Below 16 GB physical RAM the heavy L package is capped at res_1138x640 (Apple: ~18 GB at 1280×720).
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.twelveGBRAM, tier: .l) == .res1138x640)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM, tier: .l) == .res1138x640)
        #expect(DepthPro2TierPolicy.preferredFunction(forPhysicalMemoryBytes: Self.sixteenGBRAM, tier: .l) == .res1280x720)

        // --- MemoryBudgetMonitor step-downs -------------------------------------------------------
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res1280x720, memoryTier: .full3x3) == .res1280x720)
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res1280x720, memoryTier: .reduced2x2) == .res1138x640)
        #expect(DepthPro2TierPolicy.steppedDownFunction(.res1280x720, memoryTier: .singlePass) == .res854x480)
        let planPressure = DepthPro2TierPolicy.executionPlan(
            tier: .b,
            forPhysicalMemoryBytes: Self.iphone17ProMaxRAM,
            memoryTier: .singlePass
        )
        #expect(planPressure.function == .res854x480)
        #expect(planPressure.tileGridSide == 1)
        let planReduced = DepthPro2TierPolicy.executionPlan(
            tier: .b,
            forPhysicalMemoryBytes: Self.iphone17ProMaxRAM,
            memoryTier: .reduced2x2
        )
        #expect(planReduced.function == .res1138x640)
        #expect(planReduced.tileGridSide == 1)

        // --- Recommended package per RAM class ----------------------------------------------------
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM) == .b)
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.twelveGBRAM) == .b)
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.eightGBRAM) == .s)
        #expect(DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: Self.sixGBRAM) == .s)
        #expect(abs(DepthPro2TierPolicy.ramGB(forPhysicalMemoryBytes: Self.iphone17ProMaxRAM) - 11.4) < 1e-9)

        // --- Function geometry & fallback order ---------------------------------------------------
        #expect(DepthPro2ResolutionFunction.res1280x720.pixelCount == 1280 * 720)
        #expect(DepthPro2ResolutionFunction.res854x480.pixelCount == 854 * 480)
        let pixelRatio = Double(DepthPro2ResolutionFunction.res1280x720.pixelCount)
            / Double(DepthPro2ResolutionFunction.res854x480.pixelCount)
        #expect(pixelRatio > 2.2 && pixelRatio < 2.3, "1280×720 carries ~2.25× the pixels of 854×480")
        #expect(DepthPro2CoreMLEstimator.functionFallbackOrder(preferred: .res1280x720)
            == [.res1280x720, .res1138x640, .res896x512, .res854x480, .res640x360])
        #expect(DepthPro2CoreMLEstimator.functionFallbackOrder(preferred: .res854x480) == [.res854x480, .res640x360])
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(
            preferred: .res1280x720,
            available: [.res1280x720, .res854x480]
        ) == .res1280x720)
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(
            preferred: .res1280x720,
            available: [.res896x512, .res854x480]
        ) == .res896x512)
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(
            preferred: .res1280x720,
            available: [.res854x480]
        ) == .res854x480)
        #expect(DepthPro2TierPolicy.resolvedAvailableFunction(preferred: .res1280x720, available: []) == nil)
    }

    // MARK: - ModelDownloader tier selection / persistence

    @Test("ModelDownloader selects, persists and hot-swaps between S / B / L packages")
    func modelDownloaderTierSelectionAndPersistence() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage9a-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        // Fresh install on an 11.4 GB device → B recommended by default, nothing installed yet.
        let downloader = ModelDownloader(modelsRootDirectory: root, physicalMemoryBytes: Self.iphone17ProMaxRAM)
        #expect(await downloader.currentTier() == .b)
        #expect(await downloader.currentState() == .notInstalled)
        #expect(await downloader.recommendedTier() == .b)
        #expect(await downloader.installedTiers().isEmpty)
        #expect(await downloader.compiledModelURL(for: .s).lastPathComponent == "depthpro2-s_w4.mlmodelc")
        #expect(await downloader.compiledModelURL(for: .b).lastPathComponent == "depthpro2-b_w4.mlmodelc")
        #expect(await downloader.compiledModelURL(for: .l).lastPathComponent == "depthpro2-l_w4.mlmodelc")

        // Selecting L persists the choice and reports not-installed for that tier.
        #expect(await downloader.selectTier(.l) == .notInstalled)
        #expect(await downloader.currentTier() == .l)
        let reloaded = ModelDownloader(modelsRootDirectory: root, physicalMemoryBytes: Self.sixGBRAM)
        #expect(await reloaded.currentTier() == .l, "persisted selection wins over the RAM recommendation")

        // Simulate a compiled B package on disk: a 6 GB device with no saved selection picks the
        // installed B package (recommended S is absent) and reports it ready.
        let secondRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("cineglass-stage9a-models-\(UUID().uuidString)", isDirectory: true)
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
            .appendingPathComponent("cineglass-stage9a-models-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: thirdRoot) }
        #expect(DepthPro2CoreMLEstimator.resolveModelSelection(
            explicitModelURL: nil,
            root: thirdRoot,
            physicalMemoryBytes: Self.sixGBRAM
        ) == nil)
    }
}
