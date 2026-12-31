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

/// CoreML Depth Pro 2 (`apple/DepthPro2-coreml`, S / B / L / H+ `*_w4.mlpackage` + one shared
/// `depthpro2-fov_512x896` head) estimator implementing Optical Stages 1–5 and aligned with
/// Apple's official runtime contract plus stability hardening:
///
/// * **`.cpuAndGPU` backend.** Every model loads with `MLModelConfiguration.computeUnits =
///   .cpuAndGPU` and `allowLowPrecisionAccumulationOnGPU = true`. `.all` stalls ANE compilation on
///   stateful `w4` transformer graphs on physical iPhones, so it is never requested.
/// * **Memory-safe iOS resolution defaults.** Auto mode keeps S / B on `res_640x360` Interactive
///   Preview / `res_854x480` Full Export and L / H+ on `res_640x360` single-pass. The five
///   explicit resolution presets (`res_640x360` … `res_1280x720`) are selectable on every tier
///   and step down when their estimated resident footprint exceeds 55 % of device RAM (or under
///   `MemoryBudgetMonitor` pressure); multi-tile passes are never auto-selected on iOS.
/// * **Dedicated blocking-CoreML worker queue.** Every synchronous `MLModel(contentsOf:...)`,
///   `model.makeState()` and `model.prediction(from:using:)` call runs on
///   `com.cineglass.depthpro2.worker` (`DepthPro2WorkerQueue`) bridged via checked continuations,
///   keeping Swift's cooperative pool and MainActor free.
/// * **Watchdog timeout.** Interactive Preview allows 15 s and Full Export 35 s; a timeout or
///   CoreML error publishes a clear non-blocking status and falls back to `NativeDepthFallback`
///   so Darkroom never hangs on `"Rendering preview…"`.
/// * **Live runtime telemetry + unload.** `DepthEngineRuntimeSnapshot` streams load / inferring /
///   loaded / failed states with load ms, inference ms, depth source, output resolution and a
///   resident-memory estimate. `unloadModel()` drops the cached `MLModel` inside `autoreleasepool`
///   so backgrounding and memory warnings free RAM immediately.
/// * **Temporal window isolation.** `w4` keeps a 4-frame temporal window inside Core ML state, so
///   every independent pass — the global baseline and each tile — creates a **fresh `MLState`**
///   via `model.makeState()` and passes it to `prediction(from:using:)`.
/// * **Exact metric conversion.** `depthMeters = f_px / (W * max(inverse_depth, 1e-6))`, where
///   `f_px` is the focal length in pixels of the model's H×W frame.
/// * **Stages 2–5.** Optional sequential overlapping tiles (retained for completeness; iOS policy
///   is always single-pass) with 20% overlap, each inside its own `autoreleasepool`, Huber IRLS
///   alignment, raised-cosine seam blending, and high-frequency contour fusion.
///
/// Automatically falls back to `NativeDepthFallback` (`AVDepthData` / smooth metric plane)
/// whenever no compiled model is installed yet or a prediction fails/times out.
actor DepthPro2CoreMLEstimator: DepthEstimatorProtocol {
    static let shared = DepthPro2CoreMLEstimator()
    static let modelInputWidth = 854
    static let modelInputHeight = 480
    /// Apple's default multi-resolution function inside `depthpro2-*_w4.mlpackage`.
    static let modelFunctionName = "res_854x480"
    static let maximumFusionDimension = 1536
    static let tileOverlapFraction = 0.20
    /// Minimum clamp for the normalized inverse depth (Apple model card formula).
    static let minimumNormalizedInverseDepth: Double = 1e-6

    /// Non-blocking status surfaced when the CoreML watchdog expires.
    static let timeoutFallbackMessage = "Depth Pro 2 timed out — using native depth"
    /// Non-blocking status surfaced when CoreML fails to load or predict.
    static let failureFallbackMessage = "Depth Pro 2 unavailable — using native depth"

    /// One successfully loaded multi-function CoreML package.
    ///
    /// `@unchecked Sendable`: the `MLModel` is created and every prediction runs exclusively on
    /// the serial `DepthPro2WorkerQueue`; the struct only crosses that queue's continuation.
    struct LoadedDepthModel: @unchecked Sendable {
        let model: MLModel
        let function: DepthPro2ResolutionFunction
        let inputWidth: Int
        let inputHeight: Int
        let tier: DepthPro2ModelTier
    }

    /// Timing output of one complete model pass (global baseline or fused tiles).
    private struct ModelInferenceResult: Sendable {
        let map: MetricDepthMap
        let tier: DepthPro2ModelTier
        let function: DepthPro2ResolutionFunction
        let loadMs: Double
        let inferenceMs: Double
    }

    private var loaded: LoadedDepthModel?
    /// Shared `depthpro2-fov` CoreML head, loaded once from `depthpro2-fov_512x896.mlmodelc`
    /// and reused across every tier (`S` / `B` / `L` / `H+`) until `unloadModel()`.
    private var loadedFOVModel: MLModel?
    private var loadedFOVModelURL: URL?
    private var isFOVModelLoading = false
    private let fallback: NativeDepthFallback
    /// Explicit compiled model URL override (tests / custom installs). `nil` = auto-resolve the
    /// active Depth Pro 2 tier from `Application Support/CineGlass/Models/DepthPro2/`.
    private let modelURL: URL?
    private let physicalMemoryBytes: UInt64
    private let modelsRootDirectory: URL
    /// `nil` reads the persisted Model Installer resolution preference; non-nil is a test override.
    private let resolutionPreferenceOverride: DepthPro2ResolutionPreference?
    private let worker: DepthPro2WorkerQueue
    private var loadedModelURL: URL?
    private var loadedFunction: DepthPro2ResolutionFunction?
    private var loadedTier: DepthPro2ModelTier?
    private var loadedLoadMs: Double?
    private var lastLoadDurationMs: Double = 0

    // MARK: - Runtime telemetry & unload lifecycle

    private var runtime = DepthEngineRuntimeSnapshot.idle
    private var runtimeContinuations: [UUID: AsyncStream<DepthEngineRuntimeSnapshot>.Continuation] = [:]
    /// Bumped by `unloadModel()` so an in-flight background load is discarded instead of retained.
    private var unloadGeneration = 0
    /// Lock-protected count of blocking CoreML worker operations that outlived their watchdog
    /// deadline and are still occupying the serial `DepthPro2WorkerQueue` (Stage 9B-Fix-2B).
    /// While non-zero, new CoreML work fails fast with `timedOut` so a wedged model load / FOV
    /// compile can never queue a second stall behind it — `estimateMetricDepth` falls back to
    /// `NativeDepthFallback` at once. The increments/decrements are SYNCHRONOUS (called from the
    /// watchdog's winning critical section / after the abandoned op returns), never actor hops,
    /// so an increment can never be reordered behind its matching decrement (which would leak a
    /// permanent stall mark) and the mark is always visible before the caller sees `.timedOut`.
    private final class WorkerStallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        var isStalled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return count > 0
        }

        func increment() {
            lock.lock()
            count += 1
            lock.unlock()
        }

        func decrement() {
            lock.lock()
            count = max(count - 1, 0)
            lock.unlock()
        }
    }

    private let workerStall = WorkerStallCounter()

    // MARK: - Worker stall guards (Stage 9B-Fix-2B)

    private func requireHealthyWorker() throws {
        guard !workerStall.isStalled else {
            throw DepthEstimationError.timedOut(DepthInferenceWatchdog.fullExportTimeoutSeconds)
        }
    }

    private func watchdogCallbacks(
        operation: String
    ) -> (
        onTimeout: @Sendable () -> Void,
        onLateFinish: @Sendable () -> Void
    ) {
        let stall = workerStall
        return (
            {
                stall.increment()
                AppSessionLogger.shared.log(
                    .depth,
                    level: .error,
                    "depth:watchdog-timeout operation=\(operation) — CoreML worker stalled; falling back to native depth",
                    flushImmediately: true
                )
            },
            {
                stall.decrement()
                AppSessionLogger.shared.log(
                    .depth,
                    level: .warning,
                    "depth:watchdog-late-finish operation=\(operation) — abandoned CoreML work returned",
                    flushImmediately: true
                )
            }
        )
    }

    /// Largest Depth Pro 2 resolution function at or below `function` whose estimated resident
    /// footprint fits inside `70 %` of the memory currently available to this process, or `nil`
    /// when even `640×360` does not fit (caller falls back to native depth instead of risking a
    /// Jetsam kill with L / H+ weights or a 1280×720 bucket).
    nonisolated static func memoryFittedFunction(
        _ function: DepthPro2ResolutionFunction,
        tier: DepthPro2ModelTier,
        availableBytes: UInt64
    ) -> DepthPro2ResolutionFunction? {
        let availableMB = Double(availableBytes) / 1_000_000.0
        let budgetMB = availableMB * 0.70
        for candidate in DepthPro2ResolutionFunction.orderedHighToLow
        where candidate.resolutionRank <= function.resolutionRank {
            let estimate = Double(
                DepthPro2TierPolicy.residentMemoryEstimateMB(tier: tier, function: candidate)
            )
            if estimate <= budgetMB {
                return candidate
            }
        }
        return nil
    }

    init(
        modelURL: URL? = nil,
        fallback: NativeDepthFallback = NativeDepthFallback(),
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        modelsRootDirectory: URL = ModelDownloader.defaultModelsRootDirectory(),
        resolutionPreference: DepthPro2ResolutionPreference? = nil
    ) {
        self.modelURL = modelURL
        self.fallback = fallback
        self.physicalMemoryBytes = physicalMemoryBytes
        self.modelsRootDirectory = modelsRootDirectory
        self.resolutionPreferenceOverride = resolutionPreference
        self.worker = .shared
        self.loaded = nil
        self.loadedModelURL = nil
        self.loadedFunction = nil
        self.loadedTier = nil
        self.loadedLoadMs = nil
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

    /// `true` when a compiled CoreML model can be loaded and is ready for depth inference.
    /// Re-checks the compiled model on disk so a model installed from (or switched in) the Model
    /// Installer sheet starts working without restarting the app.
    var isModelAvailable: Bool {
        get async {
            guard resolveInstalledTarget() != nil else { return false }
            do {
                return try await loadModelIfNeeded(qualityMode: .standard) != nil
            } catch {
                return false
            }
        }
    }

    /// Stage 12B batch preload: loads the same `.ultraExport` resolution function used by full
    /// batch exports once so the first item reuses it instead of clearing/reloading from the
    /// interactive `.standard` function.
    func prepareBatchDepthModel() async -> Bool {
        guard resolveInstalledTarget() != nil else { return false }
        do {
            return try await loadModelIfNeeded(qualityMode: .ultraExport) != nil
        } catch {
            return false
        }
    }

    // MARK: - Runtime telemetry stream & unload

    /// Latest runtime snapshot (load state, timings, source, resolution, memory estimate).
    func runtimeSnapshot() -> DepthEngineRuntimeSnapshot {
        runtime
    }

    /// Subscribes to live runtime state transitions, beginning with the current snapshot.
    func runtimeStream() -> AsyncStream<DepthEngineRuntimeSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<DepthEngineRuntimeSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1)
        )
        runtimeContinuations[id] = continuation
        continuation.yield(runtime)
        continuation.onTermination = { [weak self] _ in
            Task { [weak self] in
                await self?.removeRuntimeContinuation(id)
            }
        }
        return stream
    }

    private func removeRuntimeContinuation(_ id: UUID) {
        runtimeContinuations[id] = nil
    }

    private func publishRuntime() {
        let snapshot = runtime
        for continuation in runtimeContinuations.values {
            continuation.yield(snapshot)
        }
    }

    /// Drops the cached `MLModel` inside `autoreleasepool` and resets runtime state to `.unloaded`.
    /// Downloaded weights stay on disk; the next inference lazily reloads them.
    func unloadModel() {
        let hadModel = loaded != nil || loadedFOVModel != nil
        let previousTier: DepthPro2ModelTier? = loadedTier != nil ? loadedTier : runtime.lastTier
        unloadGeneration += 1
        autoreleasepool {
            loaded = nil
            loadedFOVModel = nil
        }
        loadedModelURL = nil
        loadedFunction = nil
        loadedTier = nil
        loadedLoadMs = nil
        loadedFOVModelURL = nil
        runtime.loadState = .unloaded
        runtime.residentMemoryEstimateMB = nil
        publishRuntime()
        if hadModel {
            AppSessionLogger.shared.log(
                .depth,
                "depth:unloaded previousTier=\(previousTier?.shortName ?? "none") generation=\(unloadGeneration)"
            )
        }
    }

    private func clearLoadedModel() {
        autoreleasepool {
            loaded = nil
        }
        loadedModelURL = nil
        loadedFunction = nil
        loadedTier = nil
        loadedLoadMs = nil
    }

    // MARK: - Model loading (`.cpuAndGPU` multi-function + stateful package)

    /// Model configuration for Apple's published Depth Pro 2 packages:
    /// **`.cpuAndGPU`** (Apple's official Swift runtime setting — `.all` stalls ANE compilation on
    /// stateful `w4` graphs on iOS) with low-precision GPU accumulation and the requested
    /// multi-resolution function.
    nonisolated static func makeConfiguration(
        functionName: String? = DepthPro2CoreMLEstimator.modelFunctionName
    ) -> MLModelConfiguration {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndGPU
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

    /// Synchronous CoreML load — must only be called from `DepthPro2WorkerQueue`.
    nonisolated static func loadModelSync(
        at url: URL,
        tier: DepthPro2ModelTier,
        preferredFunction: DepthPro2ResolutionFunction
    ) throws -> LoadedDepthModel {
        var lastError: Error?
        // Bounded attempts: the preferred function first, then at most ONE lower safety bucket.
        // Each `MLModel(contentsOf:)` compiles/loads a multi-hundred-MB graph, so cascading over
        // all five buckets would multiply a stalled load instead of recovering from it.
        for function in functionFallbackOrder(preferred: preferredFunction).prefix(2) {
            do {
                let configured = try MLModel(
                    contentsOf: url,
                    configuration: makeConfiguration(functionName: function.functionName)
                )
                let dimensions = resolvedInputDimensions(
                    of: configured,
                    fallbackWidth: function.width,
                    fallbackHeight: function.height
                )
                return LoadedDepthModel(
                    model: configured,
                    function: function,
                    inputWidth: dimensions.width,
                    inputHeight: dimensions.height,
                    tier: tier
                )
            } catch {
                lastError = error
            }
        }
        // Package default function (no functionName) — e.g. custom local imports.
        do {
            let defaultModel = try MLModel(
                contentsOf: url,
                configuration: makeConfiguration(functionName: nil)
            )
            let dimensions = resolvedInputDimensions(of: defaultModel)
            let function = DepthPro2ResolutionFunction.allCases.first(where: {
                $0.width == dimensions.width && $0.height == dimensions.height
            }) ?? preferredFunction
            return LoadedDepthModel(
                model: defaultModel,
                function: function,
                inputWidth: dimensions.width,
                inputHeight: dimensions.height,
                tier: tier
            )
        } catch {
            lastError = error
        }
        let detail = lastError?.localizedDescription ?? "unknown CoreML load error"
        throw DepthEstimationError.inferenceFailed(
            "CoreML could not load \(url.lastPathComponent): \(detail)"
        )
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

    private func resolveInstalledTarget() -> (tier: DepthPro2ModelTier, compiledURL: URL)? {
        guard let resolved = Self.resolveModelSelection(
            explicitModelURL: modelURL,
            root: modelsRootDirectory,
            physicalMemoryBytes: physicalMemoryBytes
        ), FileManager.default.fileExists(atPath: resolved.compiledURL.path) else {
            return nil
        }
        return resolved
    }

    private func resolvedPreference() -> DepthPro2ResolutionPreference {
        if let resolutionPreferenceOverride {
            return resolutionPreferenceOverride
        }
        return ModelDownloader.resolveInitialResolutionPreference(root: modelsRootDirectory)
    }

    /// Loads (or reuses) the compiled package for `qualityMode`, keeping only one MLModel in RAM.
    /// All blocking CoreML work runs on the dedicated worker queue under the watchdog budget.
    private func loadModelIfNeeded(qualityMode: DepthPro2QualityMode) async throws -> LoadedDepthModel? {
        guard let target = resolveInstalledTarget() else {
            if loaded != nil { clearLoadedModel() }
            lastLoadDurationMs = 0
            return nil
        }
        try requireHealthyWorker()
        let memorySnapshot = MemoryBudgetMonitor.current()
        let memoryTier = memorySnapshot.tier
        let preference = resolvedPreference()
        let desiredFunction = DepthPro2TierPolicy.preferredFunction(
            forPhysicalMemoryBytes: physicalMemoryBytes,
            tier: target.tier,
            qualityMode: qualityMode,
            memoryTier: memoryTier,
            preference: preference
        )
        // Stage 9B-Fix-2B: a static physical-RAM budget is not enough while the 48 MP frame / film
        // pool is resident. Step the resolution bucket down to what the *currently available*
        // memory can hold, or fail fast into `NativeDepthFallback` when even 640×360 won't fit.
        guard let fittedFunction = Self.memoryFittedFunction(
            desiredFunction,
            tier: target.tier,
            availableBytes: memorySnapshot.availableBytes
        ) else {
            let neededMB = DepthPro2TierPolicy.residentMemoryEstimateMB(
                tier: target.tier,
                function: desiredFunction
            )
            let freeMB = Int(memorySnapshot.availableBytes / 1_000_000)
            let message = "Depth Pro 2 \(target.tier.shortName) needs ~\(neededMB) MB — only \(freeMB) MB free."
            runtime.loadState = .failed(message)
            runtime.residentMemoryEstimateMB = nil
            publishRuntime()
            AppSessionLogger.shared.log(
                .depth,
                level: .error,
                "depth:memory-rejected tier=\(target.tier.shortName) desired=\(desiredFunction.rawValue) neededMB=\(neededMB) freeMB=\(freeMB) — falling back to native depth",
                flushImmediately: true
            )
            throw DepthEstimationError.inferenceFailed(message)
        }
        if fittedFunction != desiredFunction {
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "depth:resolution-stepdown tier=\(target.tier.shortName) desired=\(desiredFunction.rawValue) fitted=\(fittedFunction.rawValue) availableMB=\(Int(memorySnapshot.availableBytes / 1_000_000))",
                flushImmediately: true
            )
        }
        if let loaded, loadedModelURL == target.compiledURL, loadedTier == target.tier,
           loaded.function == fittedFunction {
            lastLoadDurationMs = loadedLoadMs ?? 0
            return loaded
        }
        if loaded != nil {
            clearLoadedModel()
        }
        let generation = unloadGeneration
        runtime.loadState = .loading(tier: target.tier, function: fittedFunction)
        // A new tier/resolution load must never pair the new function with a previous run's ms.
        runtime.lastInferenceMs = nil
        runtime.residentMemoryEstimateMB = nil
        publishRuntime()

        let started = ContinuousClock.now
        let timeout = DepthInferenceWatchdog.timeoutSeconds(for: qualityMode)
        let compiledURL = target.compiledURL
        let callbacks = watchdogCallbacks(operation: "load \(target.tier.shortName) \(fittedFunction.rawValue)")
        AppSessionLogger.shared.log(
            .depth,
            "depth:load-start tier=\(target.tier.shortName) function=\(fittedFunction.rawValue) quality=\(qualityMode.rawValue) backend=\(DepthPro2TierPolicy.backendLabel) timeoutS=\(Int(timeout))",
            flushImmediately: true
        )
        do {
            let loadedModel = try await DepthInferenceWatchdog.run(
                timeoutSeconds: timeout,
                onTimeout: callbacks.onTimeout,
                onLateFinish: callbacks.onLateFinish
            ) { [worker] in
                try await worker.run {
                    try Self.loadModelSync(
                        at: compiledURL,
                        tier: target.tier,
                        preferredFunction: fittedFunction
                    )
                }
            }
            let elapsed = Self.milliseconds(from: started, to: ContinuousClock.now)
            guard generation == unloadGeneration else {
                // Unloaded while CoreML was compiling (backgrounded / memory warning): discard.
                runtime.loadState = .unloaded
                runtime.residentMemoryEstimateMB = nil
                publishRuntime()
                return nil
            }
            self.loaded = loadedModel
            self.loadedModelURL = compiledURL
            self.loadedFunction = loadedModel.function
            self.loadedTier = target.tier
            self.loadedLoadMs = elapsed
            self.lastLoadDurationMs = elapsed
            let actualFunction = loadedModel.function
            runtime.loadState = .loaded(tier: target.tier, function: actualFunction, loadMs: elapsed)
            runtime.lastLoadMs = elapsed
            runtime.lastTier = target.tier
            runtime.lastFunction = actualFunction
            runtime.residentMemoryEstimateMB = DepthPro2TierPolicy.residentMemoryEstimateMB(
                tier: target.tier,
                function: actualFunction
            )
            publishRuntime()
            AppSessionLogger.shared.log(
                .depth,
                "depth:tier-loaded tier=\(target.tier.shortName) function=\(actualFunction.rawValue) loadMs=\(Int(elapsed.rounded())) estimateMB=\(runtime.residentMemoryEstimateMB ?? 0)",
                flushImmediately: true
            )
            return loadedModel
        } catch {
            runtime.loadState = .failed(Self.fallbackMessage(for: error))
            runtime.residentMemoryEstimateMB = nil
            publishRuntime()
            AppSessionLogger.shared.log(
                .depth,
                level: .error,
                "depth:load-failed tier=\(target.tier.shortName) function=\(fittedFunction.rawValue) \(Self.fallbackMessage(for: error)) — \(error.localizedDescription)",
                flushImmediately: true
            )
            throw error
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

    /// Apple's legacy demo preprocessing: aspect-fill scale (`max(W/w, H/h)`) with a centered
    /// crop of the region `[x0, x1) × [y0, y1)` onto the model's H×W frame. Kept for offline
    /// geometry parity tests; the live estimator packs upright with aspect-preserving padding.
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

    /// Upright, aspect-preserving canvas fit (never rotates a portrait 90°, never stretches).
    nonisolated static func canvasFit(
        sourceWidth: Int,
        sourceHeight: Int,
        modelWidth: Int,
        modelHeight: Int
    ) -> DepthModelCanvasFit {
        DepthPro2MetricMath.canvasFit(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
    }

    /// Focal length in pixels of the model's `W×H` canvas for an upright aspect-preserving fit.
    nonisolated static func canvasModelFocalLengthPx(
        effectiveFocalLength35mm: Double,
        sourceWidth: Int,
        sourceHeight: Int,
        modelWidth: Int,
        modelHeight: Int
    ) -> Double {
        DepthPro2MetricMath.canvasModelFocalLengthPx(
            effectiveFocalLength35mm: effectiveFocalLength35mm,
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
    }

    nonisolated static func resampleUnpaddedDepth(
        output: ModelDepthOutput,
        fit: DepthModelCanvasFit,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Double] {
        DepthPro2MetricMath.resampleUnpaddedDepth(
            output: output,
            fit: fit,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
    }

    // MARK: - DepthEstimatorProtocol

    func estimateMetricDepth(for input: DepthEstimationInput) async throws -> MetricDepthMap {
        try await estimateMetricDepth(for: input, qualityMode: .standard)
    }

    /// Depth estimation with an explicit effort mode. `.standard` (Interactive Preview) defaults
    /// to `res_640x360`; `.ultraExport` (Full Export) defaults to `res_854x480` single-pass.
    /// Timeouts / CoreML errors publish a non-blocking status and fall back to native depth.
    func estimateMetricDepth(
        for input: DepthEstimationInput,
        qualityMode: DepthPro2QualityMode
    ) async throws -> MetricDepthMap {
        let started = ContinuousClock.now
        guard resolveInstalledTarget() != nil else {
            if loaded != nil { clearLoadedModel() }
            runtime.loadState = .unloaded
            let fallbackMap = try await fallback.estimateMetricDepth(for: input)
            recordFallback(
                fallbackMap,
                error: nil,
                elapsedMs: Self.milliseconds(from: started, to: ContinuousClock.now)
            )
            return fallbackMap
        }
        do {
            let result = try await runModelPipeline(input: input, qualityMode: qualityMode)
            return applyVisionPersonFusionIfNeeded(result: result, input: input)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let fallbackMap = try await fallback.estimateMetricDepth(for: input)
            recordFallback(
                fallbackMap,
                error: error,
                elapsedMs: Self.milliseconds(from: started, to: ContinuousClock.now)
            )
            return fallbackMap
        }
    }

    /// Runs one synthetic frame through the installed model on the worker queue and returns
    /// exact timing + metric depth range for the Model Installer's Speed Self-Test card.
    /// Throws the exact CoreML / timeout error instead of silently falling back.
    func runSelfTest() async throws -> DepthEngineSelfTestResult {
        do {
            let synthetic = Self.makeSelfTestInput()
            let result = try await runModelPipeline(input: synthetic, qualityMode: .standard)
            var minMeters = Double.greatestFiniteMagnitude
            var maxMeters = 0.0
            for value in result.map.inverseDepth {
                guard value.isFinite, value > Float(Self.minimumNormalizedInverseDepth) else { continue }
                let meters = 1.0 / Double(value)
                guard meters.isFinite, meters > 0 else { continue }
                if meters < minMeters { minMeters = meters }
                if meters > maxMeters { maxMeters = meters }
            }
            guard maxMeters > 0, minMeters.isFinite else {
                throw DepthEstimationError.noValidDepth
            }
            let estimate = DepthPro2TierPolicy.residentMemoryEstimateMB(
                tier: result.tier,
                function: result.function
            )
            runtime.loadState = .loaded(tier: result.tier, function: result.function, loadMs: result.loadMs)
            runtime.lastLoadMs = result.loadMs
            runtime.lastInferenceMs = result.inferenceMs
            runtime.lastDepthSource = result.map.source
            runtime.lastOutputResolution = "\(result.map.width)×\(result.map.height)"
            runtime.residentMemoryEstimateMB = estimate
            publishRuntime()
            AppSessionLogger.shared.log(
                .depth,
                "depth:self-test tier=\(result.tier.shortName) function=\(result.function.rawValue) loadMs=\(Int(result.loadMs.rounded())) inferenceMs=\(Int(result.inferenceMs.rounded())) depthRange=\(String(format: "%.2f", minMeters))m-\(String(format: "%.2f", maxMeters))m estimateMB=\(estimate)",
                flushImmediately: true
            )
            return DepthEngineSelfTestResult(
                tier: result.tier,
                function: result.function,
                loadMs: result.loadMs,
                inferenceMs: result.inferenceMs,
                minDepthMeters: minMeters,
                maxDepthMeters: maxMeters,
                residentMemoryEstimateMB: estimate
            )
        } catch {
            recordFailure(error)
            throw error
        }
    }

    // MARK: - CoreML inference pipeline

    private func runModelPipeline(
        input: DepthEstimationInput,
        qualityMode: DepthPro2QualityMode
    ) async throws -> ModelInferenceResult {
        guard input.width > 0, input.height > 0,
              let sourceRGB = input.rgbLinear,
              sourceRGB.count >= input.width * input.height * 3 else {
            throw DepthEstimationError.invalidInput(
                "Depth Pro 2 needs width × height × 3 linear RGB pixels."
            )
        }
        guard resolveInstalledTarget() != nil else {
            throw DepthEstimationError.modelUnavailable
        }

        guard let loadedModel = try await loadModelIfNeeded(qualityMode: qualityMode) else {
            throw DepthEstimationError.modelUnavailable
        }
        let loadMs = lastLoadDurationMs

        let memoryTier = MemoryBudgetMonitor.current().tier
        let activeTier = loadedTier ?? loadedModel.tier
        let function = loadedModel.function
        let plan = DepthPro2TierPolicy.executionPlan(
            tier: activeTier,
            forPhysicalMemoryBytes: physicalMemoryBytes,
            qualityMode: qualityMode,
            memoryTier: memoryTier,
            preference: resolvedPreference()
        )
        let equivalentFocalMM = await resolveEquivalentFocalLengthMM(
            input: input,
            model: loadedModel.model
        )
        let modelWidth = loadedModel.inputWidth
        let modelHeight = loadedModel.inputHeight
        let timeoutSeconds = DepthInferenceWatchdog.timeoutSeconds(for: qualityMode)
        let inferenceStart = ContinuousClock.now
        AppSessionLogger.shared.log(
            .depth,
            "depth:infer tier=\(activeTier.shortName) function=\(function.rawValue) quality=\(qualityMode.rawValue) input=\(input.width)x\(input.height) tiles=\(plan.tileGridSide) focal=\(Int(equivalentFocalMM.rounded()))mm timeoutS=\(Int(timeoutSeconds))",
            flushImmediately: true
        )

        // --- Stage 1: global metric baseline (upright, padded, display-sRGB, fresh MLState) ----
        let globalFit = Self.canvasFit(
            sourceWidth: input.width,
            sourceHeight: input.height,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let globalHalf = Self.depthPro2InputHalf(
            sourceRGB,
            width: input.width,
            height: input.height,
            regionX0: 0,
            regionY0: 0,
            regionWidth: input.width,
            regionHeight: input.height,
            fit: globalFit
        )
        let globalFocalPx = Self.canvasModelFocalLengthPx(
            effectiveFocalLength35mm: equivalentFocalMM,
            sourceWidth: input.width,
            sourceHeight: input.height,
            modelWidth: modelWidth,
            modelHeight: modelHeight
        )
        let globalRange = Self.halfRange(globalHalf)
        AppSessionLogger.shared.log(
            .depth,
            "depth:input src=\(input.width)x\(input.height) model=\(modelWidth)x\(modelHeight) active=\(globalFit.activeWidth)x\(globalFit.activeHeight) rotated=false srgb=true range=0..1 min=\(String(format: "%.3f", globalRange.min)) max=\(String(format: "%.3f", globalRange.max)) focal35mm=\(String(format: "%.2f", equivalentFocalMM)) fPx=\(String(format: "%.2f", globalFocalPx))",
            flushImmediately: true
        )
        runtime.loadState = .inferring(tier: activeTier, function: function, step: "Global baseline")
        publishRuntime()
        let globalOutput = try await predictOnWorker(
            model: loadedModel.model,
            inputRGBHalf: globalHalf,
            inputWidth: modelWidth,
            inputHeight: modelHeight,
            focalLengthPxModel: globalFocalPx,
            timeoutSeconds: timeoutSeconds
        )

        let workingScale = min(
            1.0,
            Double(Self.maximumFusionDimension) / Double(max(input.width, input.height))
        )
        let workingWidth = max(Int((Double(input.width) * workingScale).rounded()), 1)
        let workingHeight = max(Int((Double(input.height) * workingScale).rounded()), 1)
        let globalDepthWorking = Self.resampleUnpaddedDepth(
            output: globalOutput,
            fit: globalFit,
            targetWidth: workingWidth,
            targetHeight: workingHeight
        )

        // iOS policy is always single-pass (`tileGridSide == 1`); Stages 2–5 remain available for
        // non-iOS / future opt-in plans but are never auto-selected.
        guard plan.tileGridSide > 1 else {
            let map = Self.metricMap(
                fromDepthMeters: globalDepthWorking,
                width: workingWidth,
                height: workingHeight,
                equivalentFocalMM: equivalentFocalMM,
                source: .depthPro2Global
            )
            return finishInference(
                map: map,
                tier: activeTier,
                function: function,
                loadMs: loadMs,
                inferenceStart: inferenceStart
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

        for (tileIndex, region) in regions.enumerated() {
            runtime.loadState = .inferring(
                tier: activeTier,
                function: function,
                step: "Tile \(tileIndex + 1)/\(regions.count)"
            )
            publishRuntime()
            // Each tile is its own independent prediction: upright aspect-preserving fit, fresh MLState.
            let regionWidth = max(region.x1 - region.x0, 1)
            let regionHeight = max(region.y1 - region.y0, 1)
            let tileFit = Self.canvasFit(
                sourceWidth: regionWidth,
                sourceHeight: regionHeight,
                modelWidth: modelWidth,
                modelHeight: modelHeight
            )
            let tileHalf = Self.depthPro2InputHalf(
                sourceRGB,
                width: input.width,
                height: input.height,
                regionX0: region.x0,
                regionY0: region.y0,
                regionWidth: regionWidth,
                regionHeight: regionHeight,
                fit: tileFit
            )
            let fullPixelFocalPx = (equivalentFocalMM / 36.0)
                * Double(max(max(input.width, 1), max(input.height, 1)))
            let tileFocalPx = max(fullPixelFocalPx * tileFit.scale, 1.0)
            let tileOutput = try await predictOnWorker(
                model: loadedModel.model,
                inputRGBHalf: tileHalf,
                inputWidth: modelWidth,
                inputHeight: modelHeight,
                focalLengthPxModel: tileFocalPx,
                timeoutSeconds: timeoutSeconds
            )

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

            var tileDepth = Self.resampleUnpaddedDepth(
                output: tileOutput,
                fit: tileFit,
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
        let fusedMap = Self.metricMap(
            fromDepthMeters: fusedDepth,
            width: workingWidth,
            height: workingHeight,
            equivalentFocalMM: equivalentFocalMM,
            source: .depthPro2Tiled
        )
        return finishInference(
            map: fusedMap,
            tier: activeTier,
            function: function,
            loadMs: loadMs,
            inferenceStart: inferenceStart
        )
    }

    // MARK: - Hybrid Depth Pro 2 + Apple Vision person/hair matting

    /// Applies Apple Vision person/hair matting + in-mask depth repair to a fresh Depth Pro 2
    /// map (Darkroom edit & export depth estimation) when the Settings → Edit Depth toggle is on.
    /// Logs `depth:vision-matte enabled=... persons=... coveragePct=... repairedPct=...
    /// faceDepthM=... elapsedMs=...` for every attempt.
    private func applyVisionPersonFusionIfNeeded(
        result: ModelInferenceResult,
        input: DepthEstimationInput
    ) -> MetricDepthMap {
        let map = result.map
        guard map.source == .depthPro2Global || map.source == .depthPro2Tiled else {
            return map
        }
        let enabled = VisionPersonDepthFusion.isVisionPersonMattingEnabled()
        guard enabled else {
            AppSessionLogger.shared.log(
                .depth,
                "depth:vision-matte enabled=false persons=0 coveragePct=0.0 repairedPct=0.0 faceDepthM=none elapsedMs=0",
                flushImmediately: true
            )
            return map
        }
        guard input.width > 0, input.height > 0,
              let rgb = input.rgbLinear,
              rgb.count >= input.width * input.height * 3 else {
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "depth:vision-matte enabled=true persons=0 coveragePct=0.0 repairedPct=0.0 faceDepthM=none elapsedMs=0 reason=no-rgb",
                flushImmediately: true
            )
            return map
        }
        let depthMeters: [Double] = map.inverseDepth.map { value in
            guard value.isFinite, value > 1e-6 else { return 0 }
            return 1.0 / Double(value)
        }
        let summary = VisionPersonDepthFusion.enhance(
            depthMeters: depthMeters,
            width: map.width,
            height: map.height,
            rgbLinear: rgb,
            rgbWidth: input.width,
            rgbHeight: input.height
        )
        let coveragePct = String(format: "%.1f", summary.coverage * 100.0)
        let repairedPct = String(format: "%.1f", summary.repairedFraction * 100.0)
        let faceText = summary.faceDepthMeters.map { String(format: "%.2f", $0) } ?? "none"
        AppSessionLogger.shared.log(
            .depth,
            "depth:vision-matte enabled=true persons=\(summary.personCount) coveragePct=\(coveragePct) repairedPct=\(repairedPct) faceDepthM=\(faceText) elapsedMs=\(Int(summary.elapsedMilliseconds.rounded()))",
            flushImmediately: true
        )
        guard let fusedDepth = summary.depthMeters else { return map }
        var inverse = [Float](repeating: 0, count: map.width * map.height)
        for index in 0..<min(fusedDepth.count, inverse.count) {
            let depth = fusedDepth[index]
            guard depth.isFinite, depth > 0 else { continue }
            inverse[index] = Float(min(max(1.0 / depth, 1e-4), 20.0))
        }
        return MetricDepthMap(
            width: map.width,
            height: map.height,
            inverseDepth: inverse,
            focalLengthPx: map.focalLengthPx,
            source: map.source,
            personMatte: summary.matte
        )
    }

    private func finishInference(
        map: MetricDepthMap,
        tier: DepthPro2ModelTier,
        function: DepthPro2ResolutionFunction,
        loadMs: Double,
        inferenceStart: ContinuousClock.Instant
    ) -> ModelInferenceResult {
        let inferenceMs = Self.milliseconds(from: inferenceStart, to: ContinuousClock.now)
        runtime.loadState = .loaded(tier: tier, function: function, loadMs: loadMs)
        runtime.lastLoadMs = loadMs
        runtime.lastInferenceMs = inferenceMs
        runtime.lastDepthSource = map.source
        runtime.lastTier = tier
        runtime.lastFunction = function
        runtime.lastOutputResolution = "\(map.width)×\(map.height)"
        runtime.residentMemoryEstimateMB = DepthPro2TierPolicy.residentMemoryEstimateMB(
            tier: tier,
            function: function
        )
        publishRuntime()
        AppSessionLogger.shared.log(
            .depth,
            "depth:inference tier=\(tier.shortName) function=\(function.rawValue) source=\(map.source.rawValue) output=\(map.width)x\(map.height) inferenceMs=\(Int(inferenceMs.rounded())) loadMs=\(Int(loadMs.rounded())) estimateMB=\(runtime.residentMemoryEstimateMB ?? 0)",
            flushImmediately: true
        )
        return ModelInferenceResult(
            map: map,
            tier: tier,
            function: function,
            loadMs: loadMs,
            inferenceMs: inferenceMs
        )
    }

    /// Runs one CoreML prediction (`model.makeState()` + `prediction(from:using:)`) on the
    /// dedicated blocking-CoreML worker queue with the effort-appropriate watchdog.
    private func predictOnWorker(
        model: MLModel,
        inputRGBHalf: [Float16],
        inputWidth: Int,
        inputHeight: Int,
        focalLengthPxModel: Double,
        timeoutSeconds: Double
    ) async throws -> ModelDepthOutput {
        try requireHealthyWorker()
        let callbacks = watchdogCallbacks(operation: "predict \(inputWidth)x\(inputHeight)")
        let modelBox = QueueConfinedBox(model)
        let inputBox = QueueConfinedBox(inputRGBHalf)
        return try await DepthInferenceWatchdog.run(
            timeoutSeconds: timeoutSeconds,
            onTimeout: callbacks.onTimeout,
            onLateFinish: callbacks.onLateFinish
        ) { [worker] in
            try await worker.run {
                try autoreleasepool {
                    try Self.predictDepth(
                        model: modelBox.value,
                        inputRGBHalf: inputBox.value,
                        inputWidth: inputWidth,
                        inputHeight: inputHeight,
                        focalLengthPxModel: focalLengthPxModel
                    )
                }
            }
        }
    }

    // MARK: - Fallback status recording

    /// Non-blocking status copy for a timeout or CoreML failure.
    nonisolated static func fallbackMessage(for error: Error) -> String {
        if let estimationError = error as? DepthEstimationError,
           case .timedOut = estimationError {
            return timeoutFallbackMessage
        }
        return failureFallbackMessage
    }

    private func recordFallback(
        _ map: MetricDepthMap,
        error: Error?,
        elapsedMs: Double
    ) {
        if let error {
            runtime.loadState = .failed(Self.fallbackMessage(for: error))
            runtime.residentMemoryEstimateMB = nil
            if let estimationError = error as? DepthEstimationError,
               case .timedOut = estimationError,
               loaded != nil {
                clearLoadedModel()
            }
        }
        runtime.lastInferenceMs = elapsedMs
        runtime.lastDepthSource = map.source
        runtime.lastOutputResolution = "\(map.width)×\(map.height)"
        publishRuntime()
        if let error {
            AppSessionLogger.shared.log(
                .depth,
                level: .error,
                "depth:fallback source=\(map.source.rawValue) output=\(map.width)x\(map.height) elapsedMs=\(Int(elapsedMs.rounded())) reason=\(Self.fallbackMessage(for: error)) detail=\(error.localizedDescription)",
                flushImmediately: true
            )
        } else {
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "depth:fallback source=\(map.source.rawValue) output=\(map.width)x\(map.height) elapsedMs=\(Int(elapsedMs.rounded())) reason=no-installed-model",
                flushImmediately: true
            )
        }
    }

    private func recordFailure(_ error: Error) {
        runtime.loadState = .failed(Self.fallbackMessage(for: error))
        runtime.residentMemoryEstimateMB = nil
        publishRuntime()
        AppSessionLogger.shared.log(
            .depth,
            level: .error,
            "depth:failure \(Self.fallbackMessage(for: error)) — \(error.localizedDescription)",
            flushImmediately: true
        )
    }

    // MARK: - Self-test fixture

    /// Deterministic 320×240 linear-RGB synthetic scene with a horizon and checker texture so the
    /// Depth Pro 2 network produces a non-degenerate metric depth range.
    nonisolated static func makeSelfTestInput() -> DepthEstimationInput {
        let width = 320
        let height = 240
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            let fy = Float(y) / Float(max(height - 1, 1))
            for x in 0..<width {
                let fx = Float(x) / Float(max(width - 1, 1))
                let horizon = fy < 0.55
                    ? 0.72 - 0.25 * abs(fx - 0.5)
                    : 0.12 + 0.18 * (1.0 - fy)
                let checker: Float = ((x / 16) + (y / 16)) % 2 == 0 ? 0.06 : -0.04
                let base = min(max(horizon + checker, 0.02), 0.92)
                let index = (y * width + x) * 3
                rgb[index] = base * 1.04
                rgb[index + 1] = base * 0.98
                rgb[index + 2] = base * 0.90
            }
        }
        return DepthEstimationInput(
            width: width,
            height: height,
            rgbLinear: rgb,
            exifFocalLength35mm: 24.0
        )
    }

    nonisolated static func milliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Double {
        let components = start.duration(to: end).components
        let seconds = Double(components.seconds) * 1_000.0
        let attoseconds = Double(components.attoseconds) / 1_000_000_000_000_000.0
        let value = seconds + attoseconds
        return value.isFinite ? max(value, 0) : 0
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

    /// Pure conversion from the shared `depthpro2-fov_512x896` head output (horizontal and
    /// vertical FOV in degrees of the 16:9 crop) to a 35mm-equivalent focal length.
    ///
    /// Apple's `FieldOfView.focalPixels` uses the vertical FOV over the 16:9 crop height
    /// `min(H, W · 9/16)` (`504 px` for the 896×512 package); a 36 mm full-frame width spans the
    /// 896 px package width, so `f_eq = focalPx · 36 / W`. Horizontal FOV is a backup when the
    /// vertical component is invalid.
    nonisolated static func equivalentFocalLengthMM(
        horizontalFOVDegrees: Double,
        verticalFOVDegrees: Double,
        modelWidth: Int = DepthPro2FOVModel.shared.inputWidth,
        modelHeight: Int = DepthPro2FOVModel.shared.inputHeight
    ) -> Double? {
        let width = Double(max(modelWidth, 1))
        let height = Double(max(modelHeight, 1))
        let vertical = verticalFOVDegrees
        if vertical.isFinite, vertical > 1.0, vertical < 179.0 {
            let cropHeight = min(height, width * 9.0 / 16.0)
            let radians = vertical * Double.pi / 360.0
            let focalPx = 0.5 * cropHeight / tan(radians)
            let focalMM = focalPx * 36.0 / width
            if focalMM.isFinite, focalMM > 0 {
                return focalMM
            }
        }
        let horizontal = horizontalFOVDegrees
        if horizontal.isFinite, horizontal > 1.0, horizontal < 179.0 {
            let radians = horizontal * Double.pi / 360.0
            let focalMM = 0.5 * width / tan(radians) * 36.0 / width
            if focalMM.isFinite, focalMM > 0 {
                return focalMM
            }
        }
        return nil
    }

    /// EXIF focal → shared FOV head when EXIF is missing → model metadata FOV → 50 mm default.
    private func resolveEquivalentFocalLengthMM(
        input: DepthEstimationInput,
        model: MLModel
    ) async -> Double {
        if let exif = input.exifFocalLength35mm, exif.isFinite, exif > 0 {
            return exif
        }
        if let fovFocal = await equivalentFocalLengthFromFOVHead(input: input),
           fovFocal.isFinite, fovFocal > 0 {
            return min(max(fovFocal, 13.0), 200.0)
        }
        return Self.resolvedEquivalentFocalLengthMM(exifFocalLength35mm: nil, model: model)
    }

    /// Apple `FieldOfView` centered 16:9 crop in source pixels: `crop = min(frame, (h·16/9, w·9/16))`
    /// centered inside the frame, then resized into the 896×512 FOV package input.
    nonisolated static func fovCropRect(width: Int, height: Int) -> DepthModelCrop {
        let w = max(width, 1)
        let h = max(height, 1)
        let cropWidth = max(min(w, h * 16 / 9), 1)
        let cropHeight = max(min(h, w * 9 / 16), 1)
        let x0 = max((w - cropWidth) / 2, 0)
        let y0 = max((h - cropHeight) / 2, 0)
        return DepthModelCrop(x0: x0, y0: y0, x1: x0 + cropWidth, y1: y0 + cropHeight)
    }

    /// Exact sRGB OETF used to approximate the display-encoded frame Apple's `FieldOfView`
    /// package receives from `CVPixelBuffer` BGRA/YUV camera frames.
    nonisolated static func srgbEncodeLinear(_ value: Float) -> Float {
        let v = value.isFinite ? min(max(value, 0), 1) : 0
        if v <= 0.0031308 { return 12.92 * v }
        return 1.055 * pow(v, 1.0 / 2.4) - 0.055
    }

    nonisolated static func fovDisplayEncodedRGB(
        _ sourceRGB: [Float],
        width: Int,
        height: Int
    ) -> [Float] {
        let count = max(width * height * 3, 0)
        var output = [Float](repeating: 0, count: count)
        let limit = min(count, sourceRGB.count)
        for index in 0..<limit {
            output[index] = srgbEncodeLinear(sourceRGB[index])
        }
        return output
    }

    /// Runs the single shared `depthpro2-fov_512x896` head (when installed) on Apple's centered
    /// 16:9 crop of the display-encoded (sRGB) still frame, reusing one loaded `MLModel` across
    /// every depth tier. Stills have one frame, so this uses a single prediction rather than
    /// Apple's 16-frame temporal median for live video. Returns `nil` when the head is not
    /// installed or prediction fails (caller falls back to metadata / 50 mm).
    private func equivalentFocalLengthFromFOVHead(input: DepthEstimationInput) async -> Double? {
        let compiledURL = ModelDownloader.compiledFOVModelURL(in: modelsRootDirectory)
        // Never stall a capture on the 91 MB FOV head when the file is missing, the shared
        // depth worker is wedged, or free memory is too tight to compile it — caller falls back
        // to model metadata / 50 mm immediately.
        guard !workerStall.isStalled,
              MemoryBudgetMonitor.current().availableBytes >= 600_000_000,
              FileManager.default.fileExists(atPath: compiledURL.path),
              input.width > 0, input.height > 0,
              let sourceRGB = input.rgbLinear,
              sourceRGB.count >= input.width * input.height * 3 else {
            let reason: String
            if workerStall.isStalled {
                reason = "worker-stalled"
            } else if !FileManager.default.fileExists(atPath: compiledURL.path) {
                reason = "depthpro2-fov-not-installed"
            } else if MemoryBudgetMonitor.current().availableBytes < 600_000_000 {
                reason = "low-memory"
            } else {
                reason = "invalid-input"
            }
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "depth:fov-head-skipped reason=\(reason) — using metadata / 50mm focal fallback"
            )
            return nil
        }
        let fov = DepthPro2FOVModel.shared
        let crop = Self.fovCropRect(width: input.width, height: input.height)
        let displayRGB = Self.fovDisplayEncodedRGB(sourceRGB, width: input.width, height: input.height)
        let half = Self.modelInputHalf(
            displayRGB,
            width: input.width,
            height: input.height,
            crop: crop,
            modelWidth: fov.inputWidth,
            modelHeight: fov.inputHeight
        )
        do {
            let fovModel = try await loadFOVModelIfNeeded(at: compiledURL)
            let callbacks = watchdogCallbacks(operation: "fov-predict")
            let modelBox = QueueConfinedBox(fovModel)
            let inputBox = QueueConfinedBox(half)
            let degrees = try await DepthInferenceWatchdog.run(
                timeoutSeconds: DepthInferenceWatchdog.interactiveTimeoutSeconds,
                onTimeout: callbacks.onTimeout,
                onLateFinish: callbacks.onLateFinish
            ) { [worker] in
                try await worker.run {
                    try autoreleasepool {
                        try Self.predictFOV(
                            model: modelBox.value,
                            inputRGBHalf: inputBox.value,
                            inputWidth: fov.inputWidth,
                            inputHeight: fov.inputHeight
                        )
                    }
                }
            }
            return Self.equivalentFocalLengthMM(
                horizontalFOVDegrees: degrees.horizontal,
                verticalFOVDegrees: degrees.vertical,
                modelWidth: fov.inputWidth,
                modelHeight: fov.inputHeight
            )
        } catch {
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "depth:fov-head-failed — \(error.localizedDescription); using metadata / 50mm focal fallback",
                flushImmediately: true
            )
            return nil
        }
    }

    /// Lazily loads (and caches) the shared FOV head model on the blocking CoreML worker queue.
    private func loadFOVModelIfNeeded(at url: URL) async throws -> MLModel {
        if let loadedFOVModel, loadedFOVModelURL == url {
            return loadedFOVModel
        }
        // Actor reentrancy guard: a concurrent EXIF-less request falls back to metadata instead
        // of duplicating a second 91 MB FOV model load while the first is compiling.
        guard !isFOVModelLoading else {
            throw CancellationError()
        }
        try requireHealthyWorker()
        isFOVModelLoading = true
        defer { isFOVModelLoading = false }
        let generation = unloadGeneration
        let callbacks = watchdogCallbacks(operation: "fov-load")
        let boxed = try await DepthInferenceWatchdog.run(
            timeoutSeconds: DepthInferenceWatchdog.interactiveTimeoutSeconds,
            onTimeout: callbacks.onTimeout,
            onLateFinish: callbacks.onLateFinish
        ) { [worker] in
            try await worker.run {
                try autoreleasepool {
                    let configuration = Self.makeConfiguration(functionName: nil)
                    return QueueConfinedBox(try MLModel(contentsOf: url, configuration: configuration))
                }
            }
        }
        guard generation == unloadGeneration else {
            // Unloaded (backgrounded / memory warning) while the FOV head compiled: discard it.
            throw CancellationError()
        }
        loadedFOVModel = boxed.value
        loadedFOVModelURL = url
        return boxed.value
    }

    /// Runs one `depthpro2-fov_512x896` prediction (`frame` float16 NCHW in `[0, 1]` → `fov` (1,2)
    /// horizontal/vertical degrees) on the blocking CoreML worker queue.
    private nonisolated static func predictFOV(
        model: MLModel,
        inputRGBHalf: [Float16],
        inputWidth: Int,
        inputHeight: Int
    ) throws -> (horizontal: Double, vertical: Double) {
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
            throw DepthEstimationError.inferenceFailed("FOV model has no input feature.")
        }
        guard let arrayConstraint = inputDescription.multiArrayConstraint else {
            throw DepthEstimationError.inferenceFailed("FOV model input is not a multi-array.")
        }
        let shape = arrayConstraint.shape.map { $0.intValue }
        guard !shape.isEmpty else {
            throw DepthEstimationError.inferenceFailed("FOV model input has empty shape.")
        }
        let dataType: MLMultiArrayDataType = arrayConstraint.dataType == .float16 ? .float16 : .float32
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: dataType)
        try Self.fillMultiArray(
            array,
            shape: shape,
            inputRGBHalf: inputRGBHalf,
            inputWidth: inputWidth,
            inputHeight: inputHeight
        )
        let provider = try MLDictionaryFeatureProvider(
            dictionary: [inputName: MLFeatureValue(multiArray: array)]
        )
        // Fresh `MLState` for every FOV prediction (zero temporal state bleed between photos).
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
        if description.outputDescriptionsByName["fov"] != nil {
            outputName = "fov"
        } else if let firstOutput = description.outputDescriptionsByName.first {
            outputName = firstOutput.key
        } else {
            throw DepthEstimationError.inferenceFailed("FOV model has no output feature.")
        }
        guard let feature = prediction.featureValue(for: outputName),
              let values = feature.multiArrayValue,
              values.count >= 2 else {
            throw DepthEstimationError.inferenceFailed("FOV model omitted its field-of-view output.")
        }
        let horizontal = values[0].doubleValue
        let vertical = values[1].doubleValue
        guard horizontal.isFinite, vertical.isFinite else {
            throw DepthEstimationError.inferenceFailed("FOV model returned non-finite degrees.")
        }
        return (horizontal, vertical)
    }

    // MARK: - Model input preparation (upright padded display-sRGB + float16 NCHW)

    /// Neutral mid-grey fill (`0.5` in sRGB `[0, 1]`) for inactive padded canvas sidebars.
    static let depthInputPaddingSRGB: Float = 0.5

    /// Packs a source region upright into the model's `W×H` canvas:
    /// * keeps the source orientation (never rotates a portrait 90° sideways);
    /// * fits the region inside the canvas isotropically (no anisotropic stretch);
    /// * pads inactive sidebars with neutral mid-grey `0.5` in sRGB `[0, 1]` (a portrait crop
    ///   fills only ~37 % of the 16:9 canvas; edge-column smearing bled skin/wall into 63 % of
    ///   the frame and biased the global depth prior);
    /// * converts scene-linear RGB to **display-referred sRGB in `[0, 1]`** via the exact sRGB
    ///   OETF — Apple's `depthpro2-*_w4.mlpackage` `frame` input expects float16 RGB in
    ///   `[0, 1]`, never `[-1, 1]`.
    nonisolated static func depthPro2InputHalf(
        _ sourceRGB: [Float],
        width: Int,
        height: Int,
        regionX0: Int,
        regionY0: Int,
        regionWidth: Int,
        regionHeight: Int,
        fit: DepthModelCanvasFit
    ) -> [Float16] {
        let modelWidth = max(fit.modelWidth, 1)
        let modelHeight = max(fit.modelHeight, 1)
        let area = max(modelWidth * modelHeight * 3, 0)
        let padding = Float16(depthInputPaddingSRGB)
        guard width > 0, height > 0, regionWidth > 0, regionHeight > 0,
              regionX0 >= 0, regionY0 >= 0,
              regionX0 + regionWidth <= width, regionY0 + regionHeight <= height,
              sourceRGB.count >= width * height * 3,
              fit.scale.isFinite, fit.scale > 0 else {
            return [Float16](repeating: padding, count: area)
        }
        // Display-referred sRGB in [0, 1] prepared once for the whole source.
        var display = [Float](repeating: 0, count: width * height * 3)
        let sourceCount = width * height * 3
        for index in 0..<min(sourceCount, sourceRGB.count) {
            let srgb = srgbEncodeLinear(sourceRGB[index])
            display[index] = min(max(srgb, 0), 1)
        }
        let scale = fit.scale
        let activeOriginX = (Double(modelWidth) - Double(regionWidth) * scale) * 0.5
        let activeOriginY = (Double(modelHeight) - Double(regionHeight) * scale) * 0.5
        let regionMaxX = regionX0 + regionWidth - 1
        let regionMaxY = regionY0 + regionHeight - 1
        let activeSpanX = Double(regionWidth)
        let activeSpanY = Double(regionHeight)
        var output = [Float16](repeating: padding, count: area)
        for y in 0..<modelHeight {
            let canvasY = Double(y) + 0.5
            let uY = (canvasY - activeOriginY) / scale
            if uY < 0 || uY > activeSpanY {
                continue
            }
            let rawY = Double(regionY0) + uY - 0.5
            let sourceY = min(max(rawY, Double(regionY0)), Double(regionMaxY))
            let y0 = min(max(Int(floor(sourceY)), regionY0), regionMaxY)
            let y1 = min(y0 + 1, regionMaxY)
            let fy = Float(sourceY - Double(y0))
            for x in 0..<modelWidth {
                let canvasX = Double(x) + 0.5
                let uX = (canvasX - activeOriginX) / scale
                if uX < 0 || uX > activeSpanX {
                    continue
                }
                let rawX = Double(regionX0) + uX - 0.5
                let sourceX = min(max(rawX, Double(regionX0)), Double(regionMaxX))
                let x0 = min(max(Int(floor(sourceX)), regionX0), regionMaxX)
                let x1 = min(x0 + 1, regionMaxX)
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
                    let value = display[i00 + channel] * w00
                        + display[i10 + channel] * w10
                        + display[i01 + channel] * w01
                        + display[i11 + channel] * w11
                    output[outIndex + channel] = Float16(min(max(value, 0), 1))
                }
            }
        }
        return output
    }

    /// Min/max of a float16 RGB tensor (used for the `depth:input` range telemetry).
    nonisolated static func halfRange(_ values: [Float16]) -> (min: Float, max: Float) {
        var minimum: Float = 1.0
        var maximum: Float = 0.0
        for value in values {
            let sample = Float(value)
            if sample < minimum { minimum = sample }
            if sample > maximum { maximum = sample }
        }
        return values.isEmpty ? (0, 0) : (minimum, maximum)
    }

    /// Crops the aspect-fill region out of `sourceRGB` and resamples it to the model's H×W frame,
    /// returning row-major RGB float16 values in `[0, 1]`. Retained for the shared FOV head and
    /// legacy geometry helpers; the depth path uses `depthPro2InputHalf`.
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
        let focalLengthPx = max(
            (equivalentFocalMM / 36.0) * Double(max(max(width, 1), max(height, 1))),
            1.0
        )
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: source
        )
    }

    // MARK: - CoreML inference (runs only on DepthPro2WorkerQueue)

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
            // Image-typed models consume display-referred sRGB pixels in [0, 1]; the tensor is
            // already packed in that exact range by `depthPro2InputHalf`.
            let rgbFloat = inputRGBHalf.map { min(max(Float($0), 0.0), 1.0) }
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
        // Fast path for Apple Depth Pro 2 `frame`: rank-4 NCHW (1, 3, H, W), display-referred sRGB
        // packed in [0, 1] by `depthPro2InputHalf` (model contract: float16 RGB in [0, 1]).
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
