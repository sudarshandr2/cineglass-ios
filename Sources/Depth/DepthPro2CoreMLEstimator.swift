import CoreML
import CoreVideo
import Foundation

/// One overlapping source-image tile rectangle (pixel bounds, exclusive max).
private struct DepthTileRegion: Sendable, Equatable {
    let x0: Int
    let y0: Int
    let x1: Int
    let y1: Int
}

/// Input tensor layout inferred from the CoreML model's multi-array constraint.
private enum DepthInputLayout {
    case nchw
    case nhwc
    case chw
    case hwc
    case hw
}

/// CoreML Depth Pro 2 (`apple/DepthPro2-coreml`, S / B / L `*_w4.mlpackage`) estimator implementing
/// Optical Stages 1–5 and aligned with Apple's published runtime contract:
///
/// * **16-Core Neural Engine.** Every model loads with `MLModelConfiguration.computeUnits = .all`
///   (ANE + GPU Neural Accelerators + CPU) so inference runs dramatically faster on A17/A18/A19 Pro.
/// * **Selectable S / B / L packages.** Automatically loads the active tier chosen in the Model
///   Installer (or the RAM-recommended tier) and hot-swaps when the selection changes.
/// * **Multi-resolution functions.** Uses Apple's native `res_1280x720`, `res_1138x640`,
///   `res_896x512`, and `res_854x480` functions; `DepthPro2TierPolicy` picks the resolution and
///   tiling strategy from physical RAM + `MemoryBudgetMonitor` (10+ GB → `res_1280x720` single-pass,
///   Ultra Export → `res_1138x640` 2×2; 6–8 GB → `res_854x480` safe memory tiering).
/// * **Temporal window isolation.** `w4` keeps a 4-frame temporal window inside Core ML state, so
///   every independent pass — the global baseline and each tile — creates a **fresh `MLState`**
///   via `model.makeState()` and passes it to `prediction(from:using:)`.
/// * **Apple tensor contract.** Input `frame`: float16 `MLMultiArray` `(1, 3, H, W)` matching the
///   selected function's resolution, RGB in `[0, 1]`, prepared with Apple's aspect-fill crop;
///   output `inverse_depth` `(1, H, W)` is normalized by the focal length.
/// * **Exact metric conversion.** `depthMeters = f_px / (W * max(inverse_depth, 1e-6))`, where
///   `f_px` is the focal length in pixels of the model's H×W frame.
/// * **Stages 2–5.** Optional sequential overlapping tiles (2×2 for Ultra Export / memory-safe
///   tiering) with 20% overlap, each inside its own `autoreleasepool`, Huber IRLS alignment,
///   raised-cosine seam blending, and high-frequency contour fusion onto the global baseline.
///
/// Automatically falls back to `NativeDepthFallback` (`AVDepthData` / smooth metric plane)
/// whenever no compiled model is installed yet.
actor DepthPro2CoreMLEstimator: DepthEstimatorProtocol {
    static let modelInputWidth = 854
    static let modelInputHeight = 480
    /// Apple's default multi-resolution function inside `depthpro2-*_w4.mlpackage`.
    static let modelFunctionName = "res_854x480"
    static let maximumFusionDimension = 1536
    static let tileOverlapFraction = 0.20
    /// Minimum clamp for the normalized inverse depth (Apple model card formula).
    static let minimumNormalizedInverseDepth: Double = 1e-6

    /// One successfully loaded multi-function CoreML package.
    struct LoadedDepthModel {
        let model: MLModel
        let function: DepthPro2ResolutionFunction?
        let inputWidth: Int
        let inputHeight: Int
    }

    private var model: MLModel?
    private let fallback: NativeDepthFallback
    /// Explicit compiled model URL override (tests / custom installs). `nil` = auto-resolve the
    /// active Depth Pro 2 tier from `Application Support/Models/DepthPro2/`.
    private let modelURL: URL?
    private let physicalMemoryBytes: UInt64
    private var loadedModelURL: URL?
    private var loadedFunction: DepthPro2ResolutionFunction?
    private var loadedTier: DepthPro2ModelTier?
    private var modelInputWidth: Int
    private var modelInputHeight: Int

    init(
        modelURL: URL? = nil,
        fallback: NativeDepthFallback = NativeDepthFallback(),
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.modelURL = modelURL
        self.fallback = fallback
        self.physicalMemoryBytes = physicalMemoryBytes
        self.model = nil
        self.modelInputWidth = Self.modelInputWidth
        self.modelInputHeight = Self.modelInputHeight
        self.loadedModelURL = nil
        self.loadedFunction = nil
        self.loadedTier = nil
        // Synchronous nonisolated init: load directly from the static helper (no actor hop).
        if let target = Self.resolveModelSelection(
            explicitModelURL: modelURL,
            physicalMemoryBytes: physicalMemoryBytes
        ),
           FileManager.default.fileExists(atPath: target.compiledURL.path),
           let loaded = Self.loadModel(
               at: target.compiledURL,
               tier: target.tier,
               physicalMemoryBytes: physicalMemoryBytes,
               memoryTier: MemoryBudgetMonitor.current().tier,
               qualityMode: .standard,
               previousFunction: nil
           ) {
            self.model = loaded.model
            self.modelInputWidth = loaded.inputWidth
            self.modelInputHeight = loaded.inputHeight
            self.loadedModelURL = target.compiledURL
            self.loadedFunction = loaded.function
            self.loadedTier = target.tier
        }
    }

    /// Expected compiled model location for the active / recommended Depth Pro 2 tier in
    /// `Application Support/Models/DepthPro2/`.
    nonisolated static func defaultCompiledModelURL() -> URL {
        if let resolved = resolveModelSelection() {
            return resolved.compiledURL
        }
        let recommended = DepthPro2TierPolicy.recommendedTier(
            forPhysicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
        )
        return ModelDownloader.compiledModelURL(
            in: ModelDownloader.defaultModelsRootDirectory(),
            manifest: .depthPro2(for: recommended)
        )
    }

    /// Resolves which compiled package tier to load: an explicit URL, the persisted installer
    /// selection if installed, otherwise the RAM-recommended tier or any installed package.
    nonisolated static func resolveModelSelection(
        explicitModelURL: URL? = nil,
        root: URL = ModelDownloader.defaultModelsRootDirectory(),
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) -> (tier: DepthPro2ModelTier, compiledURL: URL)? {
        if let explicitModelURL {
            let tier = DepthPro2ModelTier.from(modelID: explicitModelURL.lastPathComponent) ?? .s
            return (tier, explicitModelURL)
        }
        let recommended = DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
        let selected = ModelDownloader.resolveInitialTier(root: root, preferred: recommended)
        let selectedURL = ModelDownloader.compiledModelURL(in: root, manifest: .depthPro2(for: selected))
        if FileManager.default.fileExists(atPath: selectedURL.path) {
            return (selected, selectedURL)
        }
        // The persisted selection is not installed yet: use any installed tier (recommended first).
        let order: [DepthPro2ModelTier] = [recommended] + DepthPro2ModelTier.allCases.filter { $0 != recommended }
        for tier in order {
            let url = ModelDownloader.compiledModelURL(in: root, manifest: .depthPro2(for: tier))
            if FileManager.default.fileExists(atPath: url.path) {
                return (tier, url)
            }
        }
        return nil
    }

    /// `true` when a compiled CoreML model is loaded and ready for depth inference.
    /// Re-checks the compiled model on disk so a model installed from (or switched in) the Model
    /// Installer sheet starts working without restarting the app.
    var isModelAvailable: Bool {
        reloadModelIfNeeded()
        return model != nil
    }

    // MARK: - Model loading (Apple multi-function + stateful package)

    /// Model configuration for Apple's published Depth Pro 2 packages:
    /// **`.all` compute units** (16-core Neural Engine + GPU Neural Accelerators + CPU) and the
    /// requested multi-resolution function (default `res_854x480`).
    nonisolated static func makeConfiguration(
        functionName: String? = DepthPro2CoreMLEstimator.modelFunctionName
    ) -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        configuration.allowLowPrecisionAccumulationOnGPU = true
        if let functionName, !functionName.isEmpty {
            configuration.functionName = functionName
        }
        return configuration
    }

    /// Fallback order of resolution functions to try when loading a package: the preferred
    /// function first, then progressively lower resolutions down to `res_854x480` / `res_640x360`.
    nonisolated static func functionFallbackOrder(
        preferred: DepthPro2ResolutionFunction
    ) -> [DepthPro2ResolutionFunction] {
        let descending = DepthPro2ResolutionFunction.orderedHighToLow
            .filter { $0.resolutionRank <= preferred.resolutionRank }
        return descending.isEmpty ? [.res854x480] : descending
    }

    /// Loads the best available multi-resolution function for `tier` and this device's memory.
    ///
    /// Tries the policy-preferred function (`res_1280x720` on 10+ GB RAM, `res_1138x640` for Ultra
    /// Export / L-tier cap, `res_896x512` on 8 GB, `res_854x480` on 6 GB), stepping down through
    /// the package's functions when one is missing, and finally the package default function.
    nonisolated static func loadModel(
        at url: URL,
        tier: DepthPro2ModelTier,
        physicalMemoryBytes: UInt64,
        memoryTier: DepthQualityTier,
        qualityMode: DepthPro2QualityMode = .standard,
        previousFunction: DepthPro2ResolutionFunction? = nil
    ) -> LoadedDepthModel? {
        let planned = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier
        )
        let preferred: DepthPro2ResolutionFunction
        if let previousFunction, previousFunction.resolutionRank <= planned.resolutionRank {
            preferred = previousFunction
        } else {
            preferred = planned
        }
        for function in functionFallbackOrder(preferred: preferred) {
            if let configured = try? MLModel(
                contentsOf: url,
                configuration: makeConfiguration(functionName: function.functionName)
            ) {
                let dimensions = resolvedInputDimensions(
                    of: configured,
                    fallbackWidth: function.width,
                    fallbackHeight: function.height
                )
                return LoadedDepthModel(
                    model: configured,
                    function: function,
                    inputWidth: dimensions.width,
                    inputHeight: dimensions.height
                )
            }
        }
        // Package default function (no functionName) — e.g. custom local imports.
        if let defaultModel = try? MLModel(
            contentsOf: url,
            configuration: makeConfiguration(functionName: nil)
        ) {
            let dimensions = resolvedInputDimensions(of: defaultModel)
            let function = DepthPro2ResolutionFunction.allCases.first(where: {
                $0.width == dimensions.width && $0.height == dimensions.height
            })
            return LoadedDepthModel(
                model: defaultModel,
                function: function,
                inputWidth: dimensions.width,
                inputHeight: dimensions.height
            )
        }
        return nil
    }

    /// Loads a compiled package preferring the default `res_854x480` function and falling back to
    /// the package's default function when that name is not present.
    nonisolated static func loadModel(
        at url: URL
    ) -> (model: MLModel, inputWidth: Int, inputHeight: Int)? {
        if let loaded = loadModel(
            at: url,
            tier: .s,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            memoryTier: MemoryBudgetMonitor.current().tier,
            qualityMode: .standard,
            previousFunction: .res854x480
        ) {
            return (loaded.model, loaded.inputWidth, loaded.inputHeight)
        }
        return nil
    }

    /// Reads `(1, 3, H, W)` shape from the loaded function's `frame` input, falling back to the
    /// function's expected dimensions or the package default 854×480.
    nonisolated static func resolvedInputDimensions(
        of model: MLModel,
        fallbackWidth: Int = DepthPro2CoreMLEstimator.modelInputWidth,
        fallbackHeight: Int = DepthPro2CoreMLEstimator.modelInputHeight
    ) -> (width: Int, height: Int) {
        let description = model.modelDescription
        let input = description.inputDescriptionsByName["frame"]
            ?? description.inputDescriptionsByName.first?.value
        if let shape = input?.multiArrayConstraint?.shape.map({ $0.intValue }), shape.count == 4 {
            let height = shape[2]
            let width = shape[3]
            if width > 0, height > 0 {
                return (width, height)
            }
        }
        if let image = input?.imageConstraint, image.pixelsWide > 0, image.pixelsHigh > 0 {
            return (image.pixelsWide, image.pixelsHigh)
        }
        return (fallbackWidth, fallbackHeight)
    }

    /// Hot-swaps the loaded model when the selected tier / installed package changes, and steps
    /// down to a lower-resolution function when available memory drops a `MemoryBudgetMonitor` tier.
    private func reloadModelIfNeeded() {
        let memoryTier = MemoryBudgetMonitor.current().tier
        guard let target = Self.resolveModelSelection(
            explicitModelURL: modelURL,
            physicalMemoryBytes: physicalMemoryBytes
        ) else {
            model = nil
            loadedModelURL = nil
            loadedFunction = nil
            loadedTier = nil
            return
        }
        let plan = DepthPro2TierPolicy.executionPlan(
            tier: target.tier,
            forPhysicalMemoryBytes: physicalMemoryBytes,
            qualityMode: .standard,
            memoryTier: memoryTier
        )
        let urlChanged = loadedModelURL != target.compiledURL || loadedTier != target.tier
        let shouldReload: Bool
        if model == nil || urlChanged {
            shouldReload = true
        } else if let loadedFunction {
            shouldReload = loadedFunction.resolutionRank > plan.function.resolutionRank
        } else {
            shouldReload = false
        }
        guard shouldReload else { return }
        let previous = urlChanged ? nil : loadedFunction
        if let loaded = Self.loadModel(
            at: target.compiledURL,
            tier: target.tier,
            physicalMemoryBytes: physicalMemoryBytes,
            memoryTier: memoryTier,
            qualityMode: .standard,
            previousFunction: previous
        ) {
            model = loaded.model
            modelInputWidth = loaded.inputWidth
            modelInputHeight = loaded.inputHeight
            loadedModelURL = target.compiledURL
            loadedFunction = loaded.function
            loadedTier = target.tier
        } else if urlChanged {
            // The selected package is missing or unreadable: fall back cleanly.
            model = nil
            loadedModelURL = nil
            loadedFunction = nil
            loadedTier = nil
        }
    }

    // MARK: - Apple metric conversion (delegates to pure DepthPro2MetricMath)

    /// Apple Depth Pro 2 model card: `inverse_depth` is normalized by the focal length, so
    /// `depthMeters = focalLengthPx / (W * max(normalizedInverseDepth, 1e-6))`, with `f_px` the focal
    /// length in pixels of the model's H×W frame.
    nonisolated static func metricDepthMeters(
        normalizedInverseDepth: Float,
        modelWidth: Int,
        focalLengthPx: Double
    ) -> Double {
        DepthPro2MetricMath.metricDepthMeters(
            normalizedInverseDepth: normalizedInverseDepth,
            modelWidth: modelWidth,
            focalLengthPx: focalLengthPx
        )
    }

    /// Consistent inverse metric depth (`1 / depthMeters`) stored inside `MetricDepthMap`.
    nonisolated static func inverseDepth(
        normalizedInverseDepth: Float,
        modelWidth: Int,
        focalLengthPx: Double
    ) -> Double {
        DepthPro2MetricMath.inverseDepth(
            normalizedInverseDepth: normalizedInverseDepth,
            modelWidth: modelWidth,
            focalLengthPx: focalLengthPx
        )
    }

    /// Focal length in pixels of the model's `modelWidth × modelHeight` frame.
    nonisolated static func modelFocalLengthPx(
        equivalentFocalLength35mm: Double,
        sourceWidth: Int,
        cropWidthPx: Int,
        modelWidth: Int
    ) -> Double {
        DepthPro2MetricMath.modelFocalLengthPx(
            equivalentFocalLength35mm: equivalentFocalLength35mm,
            sourceWidth: sourceWidth,
            cropWidthPx: cropWidthPx,
            modelWidth: modelWidth
        )
    }

    /// Apple's demo preprocessing: aspect-fill scale (`max(W/w, H/h)`) with a centered crop of the
    /// region `[x0, x1) × [y0, y1)` onto the model's H×W frame.
    nonisolated static func aspectFillCrop(
        x0: Int,
        y0: Int,
        x1: Int,
        y1: Int,
        modelWidth: Int = DepthPro2CoreMLEstimator.modelInputWidth,
        modelHeight: Int = DepthPro2CoreMLEstimator.modelInputHeight
    ) -> DepthModelCrop {
        DepthPro2MetricMath.aspectFillCrop(
            x0: x0,
            y0: y0,
            x1: x1,
            y1: y1,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
    }

    // MARK: - DepthEstimatorProtocol

    func estimateMetricDepth(for input: DepthEstimationInput) async throws -> MetricDepthMap {
        try await estimateMetricDepth(for: input, qualityMode: .standard)
    }

    /// Depth estimation with an explicit effort mode. `.standard` uses the single-pass
    /// `res_1280x720` function on 10+ GB devices; `.ultraExport` switches to `res_1138x640` with
    /// 2×2 sequential tiles for extra edge fidelity on the same 10+ GB memory budget.
    func estimateMetricDepth(
        for input: DepthEstimationInput,
        qualityMode: DepthPro2QualityMode
    ) async throws -> MetricDepthMap {
        reloadModelIfNeeded()
        guard let model else {
            return try await fallback.estimateMetricDepth(for: input)
        }
        guard input.width > 0, input.height > 0,
              let sourceRGB = input.rgbLinear,
              sourceRGB.count >= input.width * input.height * 3 else {
            // Without pixels the learned model cannot run; keep the app fully usable.
            return try await fallback.estimateMetricDepth(for: input)
        }

        let equivalentFocalMM = Self.resolvedEquivalentFocalLengthMM(
            exifFocalLength35mm: input.exifFocalLength35mm,
            model: model
        )
        let modelWidth = modelInputWidth
        let modelHeight = modelInputHeight
        let memoryTier = MemoryBudgetMonitor.current().tier
        let activeTier = loadedTier ?? DepthPro2TierPolicy.recommendedTier(forPhysicalMemoryBytes: physicalMemoryBytes)
        let plan = DepthPro2TierPolicy.executionPlan(
            tier: activeTier,
            forPhysicalMemoryBytes: physicalMemoryBytes,
            qualityMode: qualityMode,
            memoryTier: memoryTier
        )

        // --- Stage 1: global metric baseline (multi-res float16, fresh MLState) ----
        let globalCrop = Self.aspectFillCrop(
            x0: 0,
            y0: 0,
            x1: input.width,
            y1: input.height,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let globalHalf = Self.modelInputHalf(
            sourceRGB,
            width: input.width,
            height: input.height,
            crop: globalCrop,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let globalFocalPx = Self.modelFocalLengthPx(
            equivalentFocalLength35mm: equivalentFocalMM,
            sourceWidth: input.width,
            cropWidthPx: globalCrop.width,
            modelWidth: modelWidth
        )
        let globalOutput: ModelDepthOutput = try autoreleasepool {
            try Self.predictDepth(
                model: model,
                inputRGBHalf: globalHalf,
                inputWidth: modelWidth,
                inputHeight: modelHeight,
                focalLengthPxModel: globalFocalPx
            )
        }

        let workingScale = min(
            1.0,
            Double(Self.maximumFusionDimension) / Double(max(input.width, input.height))
        )
        let workingWidth = max(Int((Double(input.width) * workingScale).rounded()), 1)
        let workingHeight = max(Int((Double(input.height) * workingScale).rounded()), 1)
        let globalDepthWorking = Self.resampleDepthMeters(
            output: globalOutput,
            crop: globalCrop,
            regionX0: 0,
            regionY0: 0,
            regionWidth: Double(input.width),
            regionHeight: Double(input.height),
            targetWidth: workingWidth,
            targetHeight: workingHeight
        )

        // 10+ GB RAM standard plan: res_1280x720 single pass (2.25× more pixels per pass than
        // 854×480 and 3–4× faster than 3×3 tiling). 6–8 GB safe tiering also lands here when
        // available memory is tight. Ultra Export / 2×2 tiling runs Stages 2–5 below.
        guard plan.tileGridSide > 1 else {
            return Self.metricMap(
                fromDepthMeters: globalDepthWorking,
                width: workingWidth,
                height: workingHeight,
                equivalentFocalMM: equivalentFocalMM,
                source: .depthPro2Global
            )
        }

        // --- Stage 2: sequential overlapping tiled super-resolution ---------------
        let gridSide = plan.tileGridSide
        let regions = Self.tileRegions(
            width: input.width,
            height: input.height,
            gridSide: gridSide,
            overlapFraction: Self.tileOverlapFraction
        )
        var accumulator = [Double](repeating: 0, count: workingWidth * workingHeight)
        var weightSum = [Double](repeating: 0, count: workingWidth * workingHeight)
        let spacingX = Double(workingWidth) / Double(max(gridSide, 1))
        let spacingY = Double(workingHeight) / Double(max(gridSide, 1))
        let overlapWorking = max(
            Int((Self.tileOverlapFraction * min(spacingX, spacingY)).rounded()),
            1
        )

        for region in regions {
            // Each tile is its own independent prediction: aspect-fill crop, fresh MLState.
            let crop = Self.aspectFillCrop(
                x0: region.x0,
                y0: region.y0,
                x1: region.x1,
                y1: region.y1,
                modelWidth: modelWidth,
                modelHeight: modelHeight
            )
            let tileHalf = Self.modelInputHalf(
                sourceRGB,
                width: input.width,
                height: input.height,
                crop: crop,
                modelWidth: modelWidth,
                modelHeight: modelHeight
            )
            let tileFocalPx = Self.modelFocalLengthPx(
                equivalentFocalLength35mm: equivalentFocalMM,
                sourceWidth: input.width,
                cropWidthPx: crop.width,
                modelWidth: modelWidth
            )
            // One tile at a time: feature providers and MLState are released at closure exit.
            let tileOutput: ModelDepthOutput = try autoreleasepool {
                try Self.predictDepth(
                    model: model,
                    inputRGBHalf: tileHalf,
                    inputWidth: modelWidth,
                    inputHeight: modelHeight,
                    focalLengthPxModel: tileFocalPx
                )
            }

            let wx0 = max(
                Int((Double(region.x0) * Double(workingWidth) / Double(input.width)).rounded()),
                0
            )
            let wx1 = min(
                max(Int((Double(region.x1) * Double(workingWidth) / Double(input.width)).rounded()), wx0 + 1),
                workingWidth
            )
            let wy0 = max(
                Int((Double(region.y0) * Double(workingHeight) / Double(input.height)).rounded()),
                0
            )
            let wy1 = min(
                max(Int((Double(region.y1) * Double(workingHeight) / Double(input.height)).rounded()), wy0 + 1),
                workingHeight
            )
            let tileWidth = wx1 - wx0
            let tileHeight = wy1 - wy0
            guard tileWidth > 0, tileHeight > 0 else { continue }

            var tileDepth = Self.resampleDepthMeters(
                output: tileOutput,
                crop: crop,
                regionX0: Double(region.x0),
                regionY0: Double(region.y0),
                regionWidth: Double(region.x1 - region.x0),
                regionHeight: Double(region.y1 - region.y0),
                targetWidth: tileWidth,
                targetHeight: tileHeight
            )
            let baseRect = Self.extractRegion(
                globalDepthWorking,
                canvasWidth: workingWidth,
                canvasHeight: workingHeight,
                x0: wx0,
                y0: wy0,
                regionWidth: tileWidth,
                regionHeight: tileHeight
            )

            // --- Stage 3: scale/shift alignment against D_global ------------------
            let sampleCount = tileWidth * tileHeight
            let stride = max(1, Int(ceil(Double(sampleCount) / 65_536.0)))
            var fitTile = [Double]()
            var fitBase = [Double]()
            if stride == 1 {
                fitTile = tileDepth
                fitBase = baseRect
            } else {
                fitTile.reserveCapacity(sampleCount / stride + 1)
                fitBase.reserveCapacity(sampleCount / stride + 1)
                var index = 0
                while index < sampleCount {
                    fitTile.append(tileDepth[index])
                    fitBase.append(baseRect[index])
                    index += stride
                }
            }
            let alignment = TiledDepthFusion.huberIRLSAffine(
                dTile: fitTile,
                dGlobal: fitBase,
                delta: 0.05
            )
            if alignment.valid {
                for index in tileDepth.indices {
                    tileDepth[index] = alignment.a * tileDepth[index] + alignment.b
                }
            } else {
                tileDepth = baseRect
            }

            // --- Stage 4: immediate raised-cosine weighted accumulation -----------
            let taper = TileTaper(
                top: region.y0 > 0,
                left: region.x0 > 0,
                bottom: region.y1 < input.height,
                right: region.x1 < input.width
            )
            let window = TiledDepthFusion.tileWindow(
                height: tileHeight,
                width: tileWidth,
                overlap: overlapWorking,
                taper: taper
            )
            for y in 0..<tileHeight {
                let canvasRow = (wy0 + y) * workingWidth + wx0
                let tileRow = y * tileWidth
                for x in 0..<tileWidth {
                    let weight = window[tileRow + x]
                    accumulator[canvasRow + x] += tileDepth[tileRow + x] * weight
                    weightSum[canvasRow + x] += weight
                }
            }
        }

        var tiledDepth = [Double](repeating: 0, count: workingWidth * workingHeight)
        for index in tiledDepth.indices {
            tiledDepth[index] = accumulator[index] / max(weightSum[index], 1e-12)
        }

        // --- Stage 5: high-frequency contour fusion onto metric global baseline ---
        let fusedDepth = TiledDepthFusion.highFrequencyContourFusion(
            dTiled: tiledDepth,
            dGlobalUp: globalDepthWorking,
            width: workingWidth,
            height: workingHeight,
            sigmaPx: TiledDepthFusion.defaultFusionSigma(width: workingWidth)
        )
        return Self.metricMap(
            fromDepthMeters: fusedDepth,
            width: workingWidth,
            height: workingHeight,
            equivalentFocalMM: equivalentFocalMM,
            source: .depthPro2Tiled
        )
    }

    // MARK: - Tiling geometry

    /// Computes deterministic row-major overlapping tile rectangles.
    private static func tileRegions(
        width: Int,
        height: Int,
        gridSide: Int,
        overlapFraction: Double
    ) -> [DepthTileRegion] {
        guard width > 0, height > 0 else { return [] }
        let side = max(gridSide, 1)
        let coreWidth = Double(width) / Double(side)
        let coreHeight = Double(height) / Double(side)
        let overlapWidth = max(coreWidth * overlapFraction, 1.0)
        let overlapHeight = max(coreHeight * overlapFraction, 1.0)
        var regions: [DepthTileRegion] = []
        regions.reserveCapacity(side * side)
        for tileY in 0..<side {
            for tileX in 0..<side {
                let rawX0 = tileX == 0
                    ? 0.0
                    : Double(tileX) * coreWidth - 0.5 * overlapWidth
                let rawX1 = tileX == side - 1
                    ? Double(width)
                    : Double(tileX + 1) * coreWidth + 0.5 * overlapWidth
                let rawY0 = tileY == 0
                    ? 0.0
                    : Double(tileY) * coreHeight - 0.5 * overlapHeight
                let rawY1 = tileY == side - 1
                    ? Double(height)
                    : Double(tileY + 1) * coreHeight + 0.5 * overlapHeight
                let x0 = max(0, min(Int(rawX0.rounded()), width - 1))
                let y0 = max(0, min(Int(rawY0.rounded()), height - 1))
                let x1 = max(x0 + 1, min(Int(rawX1.rounded()), width))
                let y1 = max(y0 + 1, min(Int(rawY1.rounded()), height))
                regions.append(DepthTileRegion(x0: x0, y0: y0, x1: x1, y1: y1))
            }
        }
        return regions
    }

    // MARK: - Focal length resolution

    /// EXIF 35mm-equivalent focal length primary; CoreML model FOV metadata fallback.
    static func resolvedEquivalentFocalLengthMM(
        exifFocalLength35mm: Double?,
        model: MLModel?
    ) -> Double {
        if let value = exifFocalLength35mm, value.isFinite, value > 0 {
            return value
        }
        if let model,
           let creator = model.modelDescription.metadata[.creatorDefinedKey] as? [String: Any] {
            for key in ["fovDegrees", "horizontalFOVDegrees", "horizontalFOV", "fov"] {
                if let raw = creator[key] {
                    let value: Double?
                    if let number = raw as? NSNumber { value = number.doubleValue }
                    else if let text = raw as? String { value = Double(text) }
                    else { value = nil }
                    if let fov = value, fov.isFinite, fov > 1.0, fov < 179.0 {
                        let radians = fov * Double.pi / 180.0
                        let focal = 18.0 / tan(radians * 0.5)
                        if focal.isFinite, focal > 0 {
                            return min(max(focal, 13.0), 200.0)
                        }
                    }
                }
            }
        }
        return 50.0
    }

    // MARK: - Model input preparation (Apple aspect-fill + float16 NCHW)

    /// Crops the aspect-fill region out of `sourceRGB` and resamples it to the model's H×W frame,
    /// returning row-major RGB float16 values in `[0, 1]`.
    static func modelInputHalf(
        _ sourceRGB: [Float],
        width: Int,
        height: Int,
        crop: DepthModelCrop,
        modelWidth: Int,
        modelHeight: Int
    ) -> [Float16] {
        let cropWidth = crop.width
        let cropHeight = crop.height
        guard width > 0, height > 0, cropWidth > 0, cropHeight > 0,
              sourceRGB.count >= width * height * 3,
              crop.x0 >= 0, crop.y0 >= 0, crop.x1 <= width, crop.y1 <= height else {
            return [Float16](repeating: 0, count: max(modelWidth * modelHeight * 3, 0))
        }
        // Bilinear resample from the crop rect directly into the model's H×W frame.
        var output = [Float16](repeating: 0, count: modelWidth * modelHeight * 3)
        let scaleX = Double(cropWidth) / Double(max(modelWidth, 1))
        let scaleY = Double(cropHeight) / Double(max(modelHeight, 1))
        for y in 0..<modelHeight {
            let sourceY = min(
                max(Double(crop.y0) + (Double(y) + 0.5) * scaleY - 0.5, Double(crop.y0)),
                Double(crop.y1 - 1)
            )
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, crop.y1 - 1)
            let fy = Float(sourceY - Double(y0))
            for x in 0..<modelWidth {
                let sourceX = min(
                    max(Double(crop.x0) + (Double(x) + 0.5) * scaleX - 0.5, Double(crop.x0)),
                    Double(crop.x1 - 1)
                )
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, crop.x1 - 1)
                let fx = Float(sourceX - Double(x0))
                let i00 = (y0 * width + x0) * 3
                let i10 = (y0 * width + x1) * 3
                let i01 = (y1 * width + x0) * 3
                let i11 = (y1 * width + x1) * 3
                let outIndex = (y * modelWidth + x) * 3
                let w00 = (1 - fx) * (1 - fy)
                let w10 = fx * (1 - fy)
                let w01 = (1 - fx) * fy
                let w11 = fx * fy
                for channel in 0..<3 {
                    let value = sourceRGB[i00 + channel] * w00
                        + sourceRGB[i10 + channel] * w10
                        + sourceRGB[i01 + channel] * w01
                        + sourceRGB[i11 + channel] * w11
                    output[outIndex + channel] = Float16(min(max(value, 0), 1))
                }
            }
        }
        return output
    }

    // MARK: - Array resampling helpers

    /// Bilinear RGB resize (`source` row-major RGB, returns `targetWidth*targetHeight*3`).
    static func resizeRGB(
        _ source: [Float],
        width: Int,
        height: Int,
        toWidth targetWidth: Int,
        toHeight targetHeight: Int
    ) -> [Float] {
        guard width > 0, height > 0, targetWidth > 0, targetHeight > 0,
              source.count >= width * height * 3,
              width * height * 3 > 0 else {
            return []
        }
        if width == targetWidth, height == targetHeight {
            return Array(source.prefix(width * height * 3))
        }
        var output = [Float](repeating: 0, count: targetWidth * targetHeight * 3)
        let scaleX = Double(width) / Double(targetWidth)
        let scaleY = Double(height) / Double(targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(max((Double(y) + 0.5) * scaleY - 0.5, 0.0), Double(height - 1))
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, height - 1)
            let fy = Float(sourceY - Double(y0))
            for x in 0..<targetWidth {
                let sourceX = min(max((Double(x) + 0.5) * scaleX - 0.5, 0.0), Double(width - 1))
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, width - 1)
                let fx = Float(sourceX - Double(x0))
                let i00 = (y0 * width + x0) * 3
                let i10 = (y0 * width + x1) * 3
                let i01 = (y1 * width + x0) * 3
                let i11 = (y1 * width + x1) * 3
                let outIndex = (y * targetWidth + x) * 3
                let w00 = (1 - fx) * (1 - fy)
                let w10 = fx * (1 - fy)
                let w01 = (1 - fx) * fy
                let w11 = fx * fy
                for channel in 0..<3 {
                    output[outIndex + channel] = source[i00 + channel] * w00
                        + source[i10 + channel] * w10
                        + source[i01 + channel] * w01
                        + source[i11 + channel] * w11
                }
            }
        }
        return output
    }

    /// Resamples one model depth output (covering `crop`, given in absolute source pixels) onto a
    /// `targetWidth × targetHeight` canvas that spans the source region; see `DepthPro2MetricMath`.
    static func resampleDepthMeters(
        output: ModelDepthOutput,
        crop: DepthModelCrop,
        regionX0: Double,
        regionY0: Double,
        regionWidth: Double,
        regionHeight: Double,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Double] {
        DepthPro2MetricMath.resampleDepthMeters(
            output: output,
            crop: crop,
            regionX0: regionX0,
            regionY0: regionY0,
            regionWidth: regionWidth,
            regionHeight: regionHeight,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
    }

    private static func extractRegion(
        _ source: [Double],
        canvasWidth: Int,
        canvasHeight: Int,
        x0: Int,
        y0: Int,
        regionWidth: Int,
        regionHeight: Int
    ) -> [Double] {
        guard canvasWidth > 0, canvasHeight > 0, regionWidth > 0, regionHeight > 0,
              source.count >= canvasWidth * canvasHeight else {
            return [Double](repeating: 3.0, count: max(regionWidth * regionHeight, 0))
        }
        var output = [Double](repeating: 3.0, count: regionWidth * regionHeight)
        for y in 0..<regionHeight {
            let sourceRow = min(max(y0 + y, 0), canvasHeight - 1) * canvasWidth
            let outRow = y * regionWidth
            for x in 0..<regionWidth {
                let sourceX = min(max(x0 + x, 0), canvasWidth - 1)
                output[outRow + x] = source[sourceRow + sourceX]
            }
        }
        return output
    }

    private static func metricMap(
        fromDepthMeters depth: [Double],
        width: Int,
        height: Int,
        equivalentFocalMM: Double,
        source: DepthSource
    ) -> MetricDepthMap {
        let count = max(width * height, 0)
        var inverse = [Float](repeating: 0, count: count)
        for index in 0..<min(count, depth.count) {
            let value = depth[index]
            guard value.isFinite, value > 0 else { continue }
            let inv = 1.0 / value
            inverse[index] = Float(min(max(inv, 1e-4), 20.0))
        }
        let focalLengthPx = max((equivalentFocalMM / 36.0) * Double(max(width, 1)), 1.0)
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: source
        )
    }

    // MARK: - CoreML inference

    private nonisolated static func predictDepth(
        model: MLModel,
        inputRGBHalf: [Float16],
        inputWidth: Int,
        inputHeight: Int,
        focalLengthPxModel: Double
    ) throws -> ModelDepthOutput {
        let description = model.modelDescription
        let inputName: String
        let inputDescription: MLFeatureDescription
        if let frame = description.inputDescriptionsByName["frame"] {
            inputName = "frame"
            inputDescription = frame
        } else if let firstInput = description.inputDescriptionsByName.first {
            inputName = firstInput.key
            inputDescription = firstInput.value
        } else {
            throw DepthEstimationError.inferenceFailed("Model has no input feature.")
        }
        let inputFeature: MLFeatureValue

        if let imageConstraint = inputDescription.imageConstraint {
            let targetWidth = imageConstraint.pixelsWide > 0
                ? imageConstraint.pixelsWide
                : inputWidth
            let targetHeight = imageConstraint.pixelsHigh > 0
                ? imageConstraint.pixelsHigh
                : inputHeight
            let rgbFloat = inputRGBHalf.map { Float($0) }
            let resized = (targetWidth == inputWidth && targetHeight == inputHeight)
                ? rgbFloat
                : Self.resizeRGB(
                    rgbFloat,
                    width: inputWidth,
                    height: inputHeight,
                    toWidth: targetWidth,
                    toHeight: targetHeight
                )
            guard let pixelBuffer = Self.makeBGRA32PixelBuffer(
                rgb: resized,
                width: targetWidth,
                height: targetHeight
            ) else {
                throw DepthEstimationError.inferenceFailed("Could not allocate image input buffer.")
            }
            inputFeature = MLFeatureValue(pixelBuffer: pixelBuffer)
        } else if let arrayConstraint = inputDescription.multiArrayConstraint {
            let shape = arrayConstraint.shape.map { $0.intValue }
            guard !shape.isEmpty else {
                throw DepthEstimationError.inferenceFailed("Model multi-array input has empty shape.")
            }
            let shapeNumbers = shape.map { NSNumber(value: $0) }
            let dataType: MLMultiArrayDataType = arrayConstraint.dataType == .float16
                ? .float16
                : .float32
            let array = try MLMultiArray(shape: shapeNumbers, dataType: dataType)
            try Self.fillMultiArray(
                array,
                shape: shape,
                inputRGBHalf: inputRGBHalf,
                inputWidth: inputWidth,
                inputHeight: inputHeight
            )
            inputFeature = MLFeatureValue(multiArray: array)
        } else {
            throw DepthEstimationError.inferenceFailed("Unsupported input feature type.")
        }

        let featureDictionary: [String: Any] = [inputName: inputFeature]
        let provider = try MLDictionaryFeatureProvider(dictionary: featureDictionary)

        // `w4` carries a 4-frame temporal window in Core ML state. A brand-new `MLState` for every
        // independent pass (global baseline / each tile / each photo) guarantees zero leakage.
        let state: MLState? = model.makeState()
        let prediction: MLFeatureProvider
        do {
            if let state {
                prediction = try model.prediction(from: provider, using: state)
            } else {
                prediction = try model.prediction(from: provider)
            }
        } catch {
            throw DepthEstimationError.inferenceFailed(error.localizedDescription)
        }

        let outputName: String
        if description.outputDescriptionsByName["inverse_depth"] != nil {
            outputName = "inverse_depth"
        } else if let firstOutput = description.outputDescriptionsByName.first {
            outputName = firstOutput.key
        } else {
            throw DepthEstimationError.inferenceFailed("Model has no output feature.")
        }
        guard let feature = prediction.featureValue(for: outputName) else {
            throw DepthEstimationError.inferenceFailed("Model prediction omitted output feature.")
        }
        if let array = feature.multiArrayValue {
            return try Self.readMultiArrayDepth(array, focalLengthPxModel: focalLengthPxModel)
        }
        if let pixelBuffer = feature.imageBufferValue {
            return try Self.readPixelBufferDepth(pixelBuffer, focalLengthPxModel: focalLengthPxModel)
        }
        throw DepthEstimationError.inferenceFailed("Unsupported output feature type.")
    }

    private nonisolated static func fillMultiArray(
        _ array: MLMultiArray,
        shape: [Int],
        inputRGBHalf: [Float16],
        inputWidth: Int,
        inputHeight: Int
    ) throws {
        // Fast path for Apple Depth Pro 2 `frame`: rank-4 NCHW (1, 3, H, W), RGB in [0, 1].
        if shape.count == 4, shape[1] == 3, shape[2] > 0, shape[3] > 0,
           array.dataType == .float16 || array.dataType == .float32 {
            let targetHeight = shape[2]
            let targetWidth = shape[3]
            let total = targetWidth * targetHeight * 3
            let fitted: [Float16]
            if targetWidth == inputWidth, targetHeight == inputHeight,
               inputRGBHalf.count >= total {
                fitted = inputRGBHalf
            } else {
                let resized = self.resizeRGB(
                    inputRGBHalf.map { Float($0) },
                    width: inputWidth,
                    height: inputHeight,
                    toWidth: targetWidth,
                    toHeight: targetHeight
                )
                fitted = resized.map { Float16(min(max($0, 0), 1)) }
            }
            guard fitted.count >= total else {
                throw DepthEstimationError.inferenceFailed("Could not resize RGB for tensor input.")
            }
            let strides = array.strides.map { $0.intValue }
            guard strides.count == 4 else {
                throw DepthEstimationError.inferenceFailed("Unexpected multi-array strides.")
            }
            let channelStride = strides[1]
            let rowStride = strides[2]
            let columnStride = strides[3]
            if array.dataType == .float16 {
                let pointer = array.dataPointer.assumingMemoryBound(to: Float16.self)
                for channel in 0..<3 {
                    for y in 0..<targetHeight {
                        let destinationRow = channel * channelStride + y * rowStride
                        var source = y * targetWidth * 3 + channel
                        for x in 0..<targetWidth {
                            pointer[destinationRow + x * columnStride] = fitted[source]
                            source += 3
                        }
                    }
                }
            } else {
                let pointer = array.dataPointer.assumingMemoryBound(to: Float32.self)
                for channel in 0..<3 {
                    for y in 0..<targetHeight {
                        let destinationRow = channel * channelStride + y * rowStride
                        var source = y * targetWidth * 3 + channel
                        for x in 0..<targetWidth {
                            pointer[destinationRow + x * columnStride] = Float(fitted[source])
                            source += 3
                        }
                    }
                }
            }
            return
        }

        // Generic fallback for image / non-NCHW tensor inputs.
        let inputRGB = inputRGBHalf.map { Float($0) }
        let rank = shape.count
        let layout: DepthInputLayout
        let targetWidth: Int
        let targetHeight: Int
        let channelCount: Int
        if rank == 4 {
            if shape[1] == 3 {
                layout = .nchw
                targetHeight = shape[2]
                targetWidth = shape[3]
                channelCount = 3
            } else if shape[3] == 3 {
                layout = .nhwc
                targetHeight = shape[1]
                targetWidth = shape[2]
                channelCount = 3
            } else {
                layout = .nchw
                targetHeight = shape[2]
                targetWidth = shape[3]
                channelCount = shape[1]
            }
        } else if rank == 3 {
            if shape[0] == 3 {
                layout = .chw
                targetHeight = shape[1]
                targetWidth = shape[2]
                channelCount = 3
            } else if shape[2] == 3 {
                layout = .hwc
                targetHeight = shape[0]
                targetWidth = shape[1]
                channelCount = 3
            } else if shape[0] == 1 {
                layout = .chw
                targetHeight = shape[1]
                targetWidth = shape[2]
                channelCount = 1
            } else {
                layout = .hwc
                targetHeight = shape[0]
                targetWidth = shape[1]
                channelCount = shape[2]
            }
        } else if rank == 2 {
            layout = .hw
            targetHeight = shape[0]
            targetWidth = shape[1]
            channelCount = 1
        } else {
            throw DepthEstimationError.inferenceFailed("Unsupported multi-array input rank \(rank).")
        }
        guard targetWidth > 0, targetHeight > 0, channelCount > 0 else {
            throw DepthEstimationError.inferenceFailed("Invalid model input dimensions.")
        }
        let resized = Self.resizeRGB(
            inputRGB,
            width: inputWidth,
            height: inputHeight,
            toWidth: targetWidth,
            toHeight: targetHeight
        )
        guard resized.count == targetWidth * targetHeight * 3 else {
            throw DepthEstimationError.inferenceFailed("Could not resize RGB for tensor input.")
        }
        let total = shape.reduce(1) { $0 * max($1, 1) }
        var indices = [NSNumber](repeating: NSNumber(value: 0), count: rank)
        for flat in 0..<total {
            var remainder = flat
            for dimension in stride(from: rank - 1, through: 0, by: -1) {
                let extent = max(shape[dimension], 1)
                indices[dimension] = NSNumber(value: remainder % extent)
                remainder /= extent
            }
            let x: Int
            let y: Int
            let channelIndex: Int
            switch layout {
            case .nchw:
                channelIndex = indices[1].intValue
                y = indices[2].intValue
                x = indices[3].intValue
            case .nhwc:
                y = indices[1].intValue
                x = indices[2].intValue
                channelIndex = indices[3].intValue
            case .chw:
                channelIndex = indices[0].intValue
                y = indices[1].intValue
                x = indices[2].intValue
            case .hwc:
                y = indices[0].intValue
                x = indices[1].intValue
                channelIndex = indices[2].intValue
            case .hw:
                y = indices[0].intValue
                x = indices[1].intValue
                channelIndex = 0
            }
            guard x >= 0, x < targetWidth, y >= 0, y < targetHeight else { continue }
            let pixelIndex = (y * targetWidth + x) * 3
            let r = resized[pixelIndex]
            let g = resized[pixelIndex + 1]
            let b = resized[pixelIndex + 2]
            let value: Float
            if channelCount == 1 || layout == .hw {
                value = 0.2126 * r + 0.7152 * g + 0.0722 * b
            } else {
                switch channelIndex % 3 {
                case 0: value = r
                case 1: value = g
                default: value = b
                }
            }
            array[indices] = NSNumber(value: Double(value))
        }
    }

    /// Reads `inverse_depth` `(1, H, W)` and converts every normalized sample to metric depth via
    /// Apple's exact formula `f_px / (W * max(inverse_depth, 1e-6))`.
    private nonisolated static func readMultiArrayDepth(
        _ array: MLMultiArray,
        focalLengthPxModel: Double
    ) throws -> ModelDepthOutput {
        let shape = array.shape.map { $0.intValue }
        guard shape.count >= 2 else {
            throw DepthEstimationError.inferenceFailed("Depth output has rank < 2.")
        }
        let height = shape[shape.count - 2]
        let width = shape[shape.count - 1]
        guard width > 0, height > 0 else {
            throw DepthEstimationError.inferenceFailed("Depth output has zero dimensions.")
        }
        var depth = [Double](repeating: 0, count: width * height)
        let strides = array.strides.map { $0.intValue }
        if strides.count >= 2, array.dataType == .float16 {
            let strideH = strides[strides.count - 2]
            let strideW = strides[strides.count - 1]
            let pointer = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for y in 0..<height {
                let row = y * strideH
                for x in 0..<width {
                    let normalized = Float(pointer[row + x * strideW])
                    depth[y * width + x] = metricDepthMeters(
                        normalizedInverseDepth: normalized,
                        modelWidth: width,
                        focalLengthPx: focalLengthPxModel
                    )
                }
            }
            return ModelDepthOutput(width: width, height: height, depthMeters: depth)
        }
        if strides.count >= 2, array.dataType == .float32 {
            let strideH = strides[strides.count - 2]
            let strideW = strides[strides.count - 1]
            let pointer = array.dataPointer.assumingMemoryBound(to: Float32.self)
            for y in 0..<height {
                let row = y * strideH
                for x in 0..<width {
                    let normalized = pointer[row + x * strideW]
                    depth[y * width + x] = metricDepthMeters(
                        normalizedInverseDepth: normalized,
                        modelWidth: width,
                        focalLengthPx: focalLengthPxModel
                    )
                }
            }
            return ModelDepthOutput(width: width, height: height, depthMeters: depth)
        }
        let leadingZeros = [NSNumber](
            repeating: NSNumber(value: 0),
            count: max(shape.count - 2, 0)
        )
        for y in 0..<height {
            for x in 0..<width {
                var indices = leadingZeros
                indices.append(NSNumber(value: y))
                indices.append(NSNumber(value: x))
                let raw = array[indices].floatValue
                depth[y * width + x] = metricDepthMeters(
                    normalizedInverseDepth: raw,
                    modelWidth: width,
                    focalLengthPx: focalLengthPxModel
                )
            }
        }
        return ModelDepthOutput(width: width, height: height, depthMeters: depth)
    }

    private nonisolated static func readPixelBufferDepth(
        _ buffer: CVPixelBuffer,
        focalLengthPxModel: Double
    ) throws -> ModelDepthOutput {
        _ = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw DepthEstimationError.inferenceFailed("Depth output pixel buffer is empty.")
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var depth = [Double](repeating: 0, count: width * height)
        if format == kCVPixelFormatType_OneComponent32Float {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    depth[y * width + x] = metricDepthMeters(
                        normalizedInverseDepth: row[x],
                        modelWidth: width,
                        focalLengthPx: focalLengthPxModel
                    )
                }
            }
        } else if format == kCVPixelFormatType_32BGRA {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let b = Float(row[x * 4 + 0]) / 255.0
                    let g = Float(row[x * 4 + 1]) / 255.0
                    let r = Float(row[x * 4 + 2]) / 255.0
                    let normalized = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    depth[y * width + x] = metricDepthMeters(
                        normalizedInverseDepth: normalized,
                        modelWidth: width,
                        focalLengthPx: focalLengthPxModel
                    )
                }
            }
        } else {
            throw DepthEstimationError.inferenceFailed(
                "Unsupported depth output pixel format \(format)."
            )
        }
        return ModelDepthOutput(width: width, height: height, depthMeters: depth)
    }

    private static func makeBGRA32PixelBuffer(
        rgb: [Float],
        width: Int,
        height: Int
    ) -> CVPixelBuffer? {
        guard width > 0, height > 0, rgb.count >= width * height * 3 else { return nil }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            nil,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        _ = CVPixelBufferLockBaseAddress(buffer, [])
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let bytes = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = bytes.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let index = (y * width + x) * 3
                let r = min(max(rgb[index], 0), 1)
                let g = min(max(rgb[index + 1], 0), 1)
                let b = min(max(rgb[index + 2], 0), 1)
                row[x * 4 + 0] = UInt8((b * 255.0).rounded())
                row[x * 4 + 1] = UInt8((g * 255.0).rounded())
                row[x * 4 + 2] = UInt8((r * 255.0).rounded())
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }
}
