import CoreML
import CoreVideo
import Foundation

/// Local result of one CoreML depth prediction.
private struct ModelDepthOutput: Sendable {
    let width: Int
    let height: Int
    /// Row-major metric inverse depth in `1/m`.
    let inverseDepth: [Float]
}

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

/// CoreML Depth Pro 2 (`depthpro2-s_w4`) estimator implementing Optical Stages 1–5.
///
/// * Stage 1 — resizes the source image to 854×480 float16 and runs a global
///   CoreML prediction inside `autoreleasepool {}` to obtain metric inverse depth
///   `D_global` plus pixel focal length `f_px` (EXIF primary, model FOV fallback).
/// * Stage 2 — partitions the source into overlapping 3×3 (or 2×2 under memory
///   pressure) tiles with 20% overlap and runs each tile strictly sequentially
///   inside its own `autoreleasepool {}`, immediately handing the tile output to
///   `TiledDepthFusion` and releasing CoreML feature providers before the next tile.
/// * Stages 3–5 — Huber IRLS alignment, raised-cosine seam blending, and
///   high-frequency contour fusion onto the global metric baseline.
///
/// Automatically falls back to `NativeDepthFallback` (`AVDepthData` / smooth metric
/// plane) whenever the model has not been downloaded yet.
actor DepthPro2CoreMLEstimator: DepthEstimatorProtocol {
    static let modelInputWidth = 854
    static let modelInputHeight = 480
    static let maximumFusionDimension = 1536
    static let tileOverlapFraction = 0.20

    private let model: MLModel?
    private let fallback: NativeDepthFallback
    private let modelURL: URL?

    init(
        modelURL: URL? = DepthPro2CoreMLEstimator.defaultCompiledModelURL(),
        fallback: NativeDepthFallback = NativeDepthFallback()
    ) {
        self.modelURL = modelURL
        self.fallback = fallback
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuAndNeuralEngine
        configuration.allowLowPrecisionAccumulationOnGPU = true
        if let modelURL, FileManager.default.fileExists(atPath: modelURL.path) {
            self.model = try? MLModel(contentsOf: modelURL, configuration: configuration)
        } else {
            self.model = nil
        }
    }

    /// Expected compiled model location in `Application Support/Models/DepthPro2/`.
    nonisolated static func defaultCompiledModelURL() -> URL {
        ModelDownloader.compiledModelURL(
            in: ModelDownloader.defaultModelsRootDirectory(),
            manifest: .depthPro2
        )
    }

    /// `true` when a compiled CoreML model is loaded and ready for tiled inference.
    var isModelAvailable: Bool {
        model != nil
    }

    // MARK: - DepthEstimatorProtocol

    func estimateMetricDepth(for input: DepthEstimationInput) async throws -> MetricDepthMap {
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

        // --- Stage 1: global metric baseline (854×480 float16) --------------------
        let globalRGB = Self.resizeRGB(
            sourceRGB,
            width: input.width,
            height: input.height,
            toWidth: Self.modelInputWidth,
            toHeight: Self.modelInputHeight
        )
        let globalHalf = globalRGB.map { Float16(min(max($0, 0), 1)) }
        let globalOutput: ModelDepthOutput = try autoreleasepool {
            try Self.predictDepth(
                model: model,
                inputRGBHalf: globalHalf,
                inputWidth: Self.modelInputWidth,
                inputHeight: Self.modelInputHeight
            )
        }

        let tier = MemoryBudgetMonitor.current().tier
        let workingScale = min(
            1.0,
            Double(Self.maximumFusionDimension) / Double(max(input.width, input.height))
        )
        let workingWidth = max(Int((Double(input.width) * workingScale).rounded()), 1)
        let workingHeight = max(Int((Double(input.height) * workingScale).rounded()), 1)
        let globalDepthWorking = Self.resampleDepthMeters(
            output: globalOutput,
            targetWidth: workingWidth,
            targetHeight: workingHeight
        )

        guard tier != .singlePass else {
            return Self.metricMap(
                fromDepthMeters: globalDepthWorking,
                width: workingWidth,
                height: workingHeight,
                equivalentFocalMM: equivalentFocalMM,
                source: .depthPro2Global
            )
        }

        // --- Stage 2: sequential overlapping tiled super-resolution ---------------
        let gridSide = tier.tileGridSide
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
            let crop = Self.cropRGB(
                sourceRGB,
                width: input.width,
                height: input.height,
                region: region
            )
            let tileRGB = Self.resizeRGB(
                crop.rgb,
                width: crop.width,
                height: crop.height,
                toWidth: Self.modelInputWidth,
                toHeight: Self.modelInputHeight
            )
            let tileHalf = tileRGB.map { Float16(min(max($0, 0), 1)) }
            // One tile at a time: feature providers are released at closure exit.
            let tileOutput: ModelDepthOutput = try autoreleasepool {
                try Self.predictDepth(
                    model: model,
                    inputRGBHalf: tileHalf,
                    inputWidth: Self.modelInputWidth,
                    inputHeight: Self.modelInputHeight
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

    private static func cropRGB(
        _ source: [Float],
        width: Int,
        height: Int,
        region: DepthTileRegion
    ) -> (rgb: [Float], width: Int, height: Int) {
        let cropWidth = max(region.x1 - region.x0, 0)
        let cropHeight = max(region.y1 - region.y0, 0)
        guard cropWidth > 0, cropHeight > 0, source.count >= width * height * 3 else {
            return ([], 0, 0)
        }
        var output = [Float](repeating: 0, count: cropWidth * cropHeight * 3)
        for y in 0..<cropHeight {
            let sourceRow = (region.y0 + y) * width
            let outRow = y * cropWidth
            for x in 0..<cropWidth {
                let sourceIndex = (sourceRow + region.x0 + x) * 3
                let outIndex = (outRow + x) * 3
                output[outIndex] = source[sourceIndex]
                output[outIndex + 1] = source[sourceIndex + 1]
                output[outIndex + 2] = source[sourceIndex + 2]
            }
        }
        return (output, cropWidth, cropHeight)
    }

    /// Bilinearly resamples model inverse depth and converts it to metric depth meters.
    private static func resampleDepthMeters(
        output: ModelDepthOutput,
        targetWidth: Int,
        targetHeight: Int
    ) -> [Double] {
        guard output.width > 0, output.height > 0, targetWidth > 0, targetHeight > 0 else {
            return [Double](repeating: 3.0, count: max(targetWidth * targetHeight, 0))
        }
        var depth = [Double](repeating: 3.0, count: targetWidth * targetHeight)
        let scaleX = Double(output.width) / Double(targetWidth)
        let scaleY = Double(output.height) / Double(targetHeight)
        for y in 0..<targetHeight {
            let sourceY = min(max((Double(y) + 0.5) * scaleY - 0.5, 0.0), Double(output.height - 1))
            let y0 = Int(floor(sourceY))
            let y1 = min(y0 + 1, output.height - 1)
            let fy = sourceY - Double(y0)
            for x in 0..<targetWidth {
                let sourceX = min(max((Double(x) + 0.5) * scaleX - 0.5, 0.0), Double(output.width - 1))
                let x0 = Int(floor(sourceX))
                let x1 = min(x0 + 1, output.width - 1)
                let fx = sourceX - Double(x0)
                let v00 = Double(output.inverseDepth[y0 * output.width + x0])
                let v10 = Double(output.inverseDepth[y0 * output.width + x1])
                let v01 = Double(output.inverseDepth[y1 * output.width + x0])
                let v11 = Double(output.inverseDepth[y1 * output.width + x1])
                let sampled = v00 * (1 - fx) * (1 - fy)
                    + v10 * fx * (1 - fy)
                    + v01 * (1 - fx) * fy
                    + v11 * fx * fy
                let inverse = min(max(sampled.isFinite ? sampled : 0.25, 1e-4), 20.0)
                depth[y * targetWidth + x] = 1.0 / inverse
            }
        }
        return depth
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
        inputHeight: Int
    ) throws -> ModelDepthOutput {
        let description = model.modelDescription
        guard let inputEntry = description.inputDescriptionsByName.first else {
            throw DepthEstimationError.inferenceFailed("Model has no input feature.")
        }
        let inputName = inputEntry.key
        let inputDescription = inputEntry.value
        let rgbFloat = inputRGBHalf.map { Float($0) }
        let inputFeature: MLFeatureValue

        if let imageConstraint = inputDescription.imageConstraint {
            let targetWidth = imageConstraint.pixelsWide > 0
                ? imageConstraint.pixelsWide
                : inputWidth
            let targetHeight = imageConstraint.pixelsHigh > 0
                ? imageConstraint.pixelsHigh
                : inputHeight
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
                inputRGB: rgbFloat,
                inputWidth: inputWidth,
                inputHeight: inputHeight
            )
            inputFeature = MLFeatureValue(multiArray: array)
        } else {
            throw DepthEstimationError.inferenceFailed("Unsupported input feature type.")
        }

        let featureDictionary: [String: Any] = [inputName: inputFeature]
        let provider = try MLDictionaryFeatureProvider(dictionary: featureDictionary)
        let prediction: MLFeatureProvider
        do {
            prediction = try model.prediction(from: provider)
        } catch {
            throw DepthEstimationError.inferenceFailed(error.localizedDescription)
        }

        guard let outputEntry = description.outputDescriptionsByName.first else {
            throw DepthEstimationError.inferenceFailed("Model has no output feature.")
        }
        guard let feature = prediction.featureValue(for: outputEntry.key) else {
            throw DepthEstimationError.inferenceFailed("Model prediction omitted output feature.")
        }
        if let array = feature.multiArrayValue {
            return try Self.readMultiArrayDepth(array)
        }
        if let pixelBuffer = feature.imageBufferValue {
            return try Self.readPixelBufferDepth(pixelBuffer)
        }
        throw DepthEstimationError.inferenceFailed("Unsupported output feature type.")
    }

    private static func fillMultiArray(
        _ array: MLMultiArray,
        shape: [Int],
        inputRGB: [Float],
        inputWidth: Int,
        inputHeight: Int
    ) throws {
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

    private static func readMultiArrayDepth(_ array: MLMultiArray) throws -> ModelDepthOutput {
        let shape = array.shape.map { $0.intValue }
        guard shape.count >= 2 else {
            throw DepthEstimationError.inferenceFailed("Depth output has rank < 2.")
        }
        let height = shape[shape.count - 2]
        let width = shape[shape.count - 1]
        guard width > 0, height > 0 else {
            throw DepthEstimationError.inferenceFailed("Depth output has zero dimensions.")
        }
        var values = [Float](repeating: 0, count: width * height)
        let leadingZeros = [NSNumber](
            repeating: NSNumber(value: 0),
            count: max(shape.count - 2, 0)
        )
        for y in 0..<height {
            for x in 0..<width {
                var indices = leadingZeros
                indices.append(NSNumber(value: y))
                indices.append(NSNumber(value: x))
                let raw = array[indices].doubleValue
                let value = raw.isFinite ? Float(max(raw, 0)) : 0
                values[y * width + x] = value
            }
        }
        return ModelDepthOutput(width: width, height: height, inverseDepth: values)
    }

    private static func readPixelBufferDepth(_ buffer: CVPixelBuffer) throws -> ModelDepthOutput {
        _ = CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { _ = CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(buffer) else {
            throw DepthEstimationError.inferenceFailed("Depth output pixel buffer is empty.")
        }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let format = CVPixelBufferGetPixelFormatType(buffer)
        var values = [Float](repeating: 0, count: width * height)
        if format == kCVPixelFormatType_OneComponent32Float {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                for x in 0..<width {
                    let raw = Double(row[x])
                    values[y * width + x] = raw.isFinite ? Float(max(raw, 0)) : 0
                }
            }
        } else if format == kCVPixelFormatType_32BGRA {
            for y in 0..<height {
                let row = base.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<width {
                    let b = Float(row[x * 4 + 0]) / 255.0
                    let g = Float(row[x * 4 + 1]) / 255.0
                    let r = Float(row[x * 4 + 2]) / 255.0
                    values[y * width + x] = 0.2126 * r + 0.7152 * g + 0.0722 * b
                }
            }
        } else {
            throw DepthEstimationError.inferenceFailed(
                "Unsupported depth output pixel format \(format)."
            )
        }
        return ModelDepthOutput(width: width, height: height, inverseDepth: values)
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
