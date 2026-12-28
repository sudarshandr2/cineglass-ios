import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import Metal

/// Errors raised while converting RAW / HEIF / JPEG capture bytes into linear scene-referred light.
enum RawDemosaicError: Error, LocalizedError, Sendable, Equatable {
    case noImageData
    case rawFilterUnavailable
    case imageDecodeFailed
    case textureCreationFailed
    case renderFailed

    var errorDescription: String? {
        switch self {
        case .noImageData: "The capture payload contained no RAW or companion image data."
        case .rawFilterUnavailable: "CIRAWFilter could not open the RAW image data."
        case .imageDecodeFailed: "CGImageSource could not decode the companion image data."
        case .textureCreationFailed: "Metal could not allocate the linear demosaic texture."
        case .renderFailed: "Core Image could not render the linear demosaic texture."
        }
    }
}

/// Transfer function actually produced by a `CIRAWFilter` decode.
///
/// The Film V2 pipeline consumes **scene-linear** light (mid-gray ≈ 0.18). Apple's RAW filter
/// only produces that response when every look control is neutralized (`boostAmount = 0`,
/// `localToneMapAmount = 0`). When a control cannot be neutralized (newer `CIRAWFilterImpl`
/// revisions can omit SDK-declared selectors, which the selector-guarded configuration would
/// otherwise skip silently), the filter falls back to its default **display-referred SDR**
/// rendering (sRGB-encoded). Treating those display-encoded samples as scene-linear is a double
/// gamma that lifts blacks into milky grey, flattens contrast and desaturates color. This enum
/// makes the transfer explicit so the inverse sRGB EOTF is applied exactly once.
enum RawDecodeTransfer: String, Sendable, Equatable {
    /// Neutral look controls verified: Core Image output is scene-linear light.
    case sceneLinear
    /// Look controls could not all be neutralized: output is display-referred (sRGB-encoded)
    /// and must be linearized with the exact inverse sRGB EOTF.
    case displayReferredInverseSRGB
}

/// Read-back report of the neutral `CIRAWFilter` configuration actually applied by the OS.
struct NeutralFilterReport: Sendable, Equatable {
    /// Effective global tone-curve amount after configuration (`0` = linear response).
    let boostAmount: Float
    /// Effective local tone-map amount after configuration (`0` = disabled).
    let localToneMapAmount: Float
    /// Whether the filter supports local tone mapping at all (`false` for single-frame Bayer RAW).
    let localToneMapSupported: Bool
    /// Exposure stops actually applied by the filter (negative headroom decode, or `0`).
    let appliedExposureStops: Float
    /// Baseline exposure read back from the filter (as-shot DNG value, preserved).
    let appliedBaselineExposure: Float
    /// Transfer function of the rendered output.
    let transfer: RawDecodeTransfer
    /// Linear scale that restores the headroom decode back to physical scene units.
    let linearScale: Float
}

/// Film V2 Step 1 — RAW demosaic / linear sRGB input decode.
///
/// Stage 9A P0 forensic hardening (Stage 9C-Fix parity pass):
/// * **Neutral `CIRAWFilter`**: every look/tone/NR/sharpening control is explicitly switched off
///   (`boost`, `boostShadow`, `localToneMap`, `contrast`, `detail`, luminance/chroma NR, gamut
///   mapping, EDR) and shadow bias / exposure are zeroed so Apple ProRAW and Bayer DNG decode to
///   **scene-linear** light where a neutral mid-gray lands near `0.18`, never as a display-referred
///   Smart HDR image with values above `1.0`. The DNG's as-shot `BaselineExposure` is preserved
///   (zeroing it decodes the scene dark and pushes the film auto-exposure to lift the noise floor),
///   and the decode runs `-3 EV` dark so highlights above the filter's `1.0` output cap survive,
///   restored with an exact `×8` linear gain after readback. As-shot white balance is preserved
///   unless a valid override is supplied.
/// * **Verified transfer function**: the applied `boost` / local tone-map values are read back and
///   logged. If the OS revision could not neutralize the look controls, the decoder knows the
///   output is Apple's display-referred SDR rendering, renders into an sRGB destination and applies
///   the exact inverse sRGB EOTF **once** — no double gamma and no lifted display-black pedestal.
/// * **Explicit IEEE-754 half-float packing**: RAW pixels are rendered by Core Image into a
///   tightly packed `RGBAh` bitmap, converted/linearized, sanitized (non-finite / negative → 0,
///   clamped to the linear headroom bound), and uploaded with `bytesPerRow = width × 8` into an
///   `rgba16Float` texture — `Float32` or raw `UInt16` bits are never copied into a half-float
///   texture.
/// * **HEIF / JPEG fallback**: orientation is baked through ImageIO, the image is drawn into an
///   sRGB context with an explicitly aligned `bytesPerRow`, each row is read with that stride, and
///   the exact inverse sRGB EOTF converts display-encoded values back into `[0, 1]` linear light.
enum RawDemosaic {
    /// Maximum linear radiance accepted from `CIRAWFilter` (linear sRGB, mid-gray = 0.18).
    /// Values above this are clamped so a malformed decode can never poison downstream stages.
    static let maximumLinearRadiance: Float = 64.0
    /// Luma above which a pixel counts as "clipped" for the RAW decode health check.
    static let clippedLumaThreshold: Float = 4.0
    /// Highlight headroom decoded dark by `CIRAWFilter` before restoring in linear light.
    ///
    /// `CIRAWFilter` caps its output at `1.0` when EDR is disabled; decoding `-3 EV` keeps
    /// highlights up to 8× scene white intact, then the exact `2^3` linear gain is restored
    /// after readback so the 2383 print curve receives unclipped scene-linear highlights.
    static let decodeHeadroomStops: Float = 3.0

    /// Linear exposure health of a decoded RAW frame (used to reject pathological decodes).
    struct LinearExposureHealth: Sendable, Equatable {
        let pixelCount: Int
        let meanLuma: Float
        let clippedFraction: Float
        let nonFiniteCount: Int

        /// `true` when the decode is clearly broken (e.g. an all-white frame from a bad tone map).
        /// A legitimate capture never has > 50 % of pixels above 4.0 linear luma with a mean > 2.0,
        /// nor > 95 % clipped pixels, so such a decode falls back to the companion HEIF if present.
        var isPathological: Bool {
            guard pixelCount > 0 else { return false }
            if clippedFraction > 0.95 { return true }
            if meanLuma > 2.0, clippedFraction > 0.50 { return true }
            return false
        }
    }

    /// Converts a captured payload into a full-resolution linear sRGB Metal texture.
    ///
    /// RAW data is demosaiced with the neutral filter recipe above. If that decode is
    /// pathological (or fails) and a companion HEIF/JPEG exists, the companion is decoded instead
    /// so a capture can never render as a blown-out white frame.
    /// - Parameter orientationOverride: when supplied, forces the decoded RAW texture to that
    ///   orientation instead of the DNG metadata orientation. `MasterRenderCoordinator` passes
    ///   `.up` so its centered `AspectCropper.captureCropGeometry` crop/rotation is deterministic
    ///   (raw landscape sensor buffer). `nil` keeps the metadata orientation (upright output for
    ///   direct decoders such as Process Zero and the Film V2 fallback).
    static func makeLinearTexture(
        from payload: CapturedFramePayload,
        device: MTLDevice,
        orientationOverride: CGImagePropertyOrientation? = nil
    ) throws -> MTLTexture {
        let companion = payload.heifData.flatMap { $0.isEmpty ? nil : $0 }
        if let raw = payload.rawDNGData, !raw.isEmpty {
            do {
                let decoded = try autoreleasepool {
                    try demosaicRAWWithHealth(data: raw, device: device, orientationOverride: orientationOverride)
                }
                if decoded.health.isPathological, let companion {
                    if let fallback = try? autoreleasepool(invoking: {
                        try linearFromEncodedImage(data: companion, device: device)
                    }) {
                        return fallback
                    }
                }
                return decoded.texture
            } catch {
                if let companion {
                    return try autoreleasepool {
                        try linearFromEncodedImage(data: companion, device: device)
                    }
                }
                throw error
            }
        }
        if let companion {
            return try autoreleasepool {
                try linearFromEncodedImage(data: companion, device: device)
            }
        }
        throw RawDemosaicError.noImageData
    }

    /// Strictly neutral `CIRAWFilter` demosaic plus a pixel-exposure health report.
    ///
    /// The rendered output is always converted to **scene-linear** light exactly once:
    /// * neutral look controls verified (`boost = 0`, `localToneMap = 0`) → Core Image is
    ///   rendered into a linear sRGB destination and the `-3 EV` headroom decode is restored
    ///   with an exact `×8` linear gain (no clipping at 1.0, no gamma change);
    /// * look controls could not be neutralized → Core Image's default display-referred SDR
    ///   rendering is rendered into an sRGB destination and converted with the exact inverse
    ///   sRGB EOTF (no double gamma, no milky black pedestal).
    static func demosaicRAWWithHealth(
        data: Data,
        device: MTLDevice,
        neutralChromaticity: CGPoint? = nil,
        orientationOverride: CGImagePropertyOrientation? = nil
    ) throws -> (texture: MTLTexture, health: LinearExposureHealth) {
        // Render inside an autoreleasepool so CIRAWFilter / CIImage / CIContext ObjC temporaries
        // (and their full-resolution intermediate buffers) release before the Metal upload.
        var rendered: (bits: [UInt16], width: Int, height: Int, report: NeutralFilterReport) = try autoreleasepool {
            guard let filter = CIRAWFilter(imageData: data) else {
                throw RawDemosaicError.rawFilterUnavailable
            }
            let report = configureNeutralFilter(
                filter,
                neutralChromaticity: neutralChromaticity,
                orientationOverride: orientationOverride,
                headroomStops: decodeHeadroomStops
            )

            guard let outputImage = filter.outputImage else {
                throw RawDemosaicError.rawFilterUnavailable
            }
            let extent = outputImage.extent.integral
            let width = Int(extent.width)
            let height = Int(extent.height)
            guard width > 0, height > 0 else {
                throw RawDemosaicError.rawFilterUnavailable
            }
            let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB)
            let displaySpace = CGColorSpace(name: CGColorSpace.sRGB)
            guard let workingSpace = linearSpace,
                  let destinationSpace = report.transfer == .sceneLinear ? linearSpace : displaySpace else {
                throw RawDemosaicError.renderFailed
            }
            var halfBits = [UInt16](repeating: 0, count: width * height * 4)
            let normalized = outputImage.transformed(
                by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            )
            let options: [CIContextOption: Any] = [
                .workingColorSpace: workingSpace,
                .outputColorSpace: workingSpace,
                .cacheIntermediates: false
            ]
            let context = CIContext(mtlDevice: device, options: options)
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let didRender: Bool = halfBits.withUnsafeMutableBytes { raw -> Bool in
                guard let base = raw.baseAddress else { return false }
                context.render(
                    normalized,
                    toBitmap: base,
                    rowBytes: width * 4 * MemoryLayout<UInt16>.stride,
                    bounds: bounds,
                    format: .RGBAh,
                    colorSpace: destinationSpace
                )
                return true
            }
            guard didRender else {
                throw RawDemosaicError.renderFailed
            }
            return (halfBits, width, height, report)
        }
        let health = convertDecodedHalfFloatRGBAInPlace(
            &rendered.bits,
            pixelCount: rendered.width * rendered.height,
            transfer: rendered.report.transfer,
            linearScale: rendered.report.linearScale,
            maximumLinearValue: maximumLinearRadiance
        )
        AppSessionLogger.shared.log(
            .capture,
            "raw:decode \(rendered.width)x\(rendered.height) transfer=\(rendered.report.transfer.rawValue) boost=\(String(format: "%.3f", rendered.report.boostAmount)) ltm=\(String(format: "%.3f", rendered.report.localToneMapAmount)) ltmSupported=\(rendered.report.localToneMapSupported) exposure=\(String(format: "%.2f", rendered.report.appliedExposureStops)) scale=\(String(format: "%.2f", rendered.report.linearScale)) baseline=\(String(format: "%.3f", rendered.report.appliedBaselineExposure)) meanLuma=\(String(format: "%.4f", health.meanLuma)) clipped=\(String(format: "%.3f", health.clippedFraction))"
        )
        let texture = try makeHalfFloatTexture(
            bits: rendered.bits,
            width: rendered.width,
            height: rendered.height,
            device: device
        )
        return (texture, health)
    }

    /// Applies the canonical linear ProRAW / Bayer RAW recipe and reports the controls that were
    /// actually applied by the OS (WWDC21 "Capture and process ProRAW" + the real-device Bayer
    /// recipe):
    /// * zero `boost`, `boostShadow`, `localToneMap`, `contrast`, `detail`, sharpness, noise
    ///   reduction, EDR and gamut mapping, with the camera's as-shot neutral chromaticity kept;
    /// * **as-shot `BaselineExposure` preserved** — zeroing it discards the DNG's exposure plan and
    ///   decodes the scene dark, forcing the film auto-exposure to over-lift sensor noise/black;
    /// * optional `headroomStops` dark decode (`exposure = -stops`) so highlights above 1.0
    ///   survive `CIRAWFilter`'s output cap, restored exactly in linear light after readback.
    ///
    /// Every optional setter is guarded with `responds(to:)` because Core Image's
    /// `CIRAWFilterImpl` on newer iOS releases does not implement every SDK-declared property
    /// (`setDraftModeEnabled:` throws an unrecognized-selector exception on iOS 27).
    /// The returned `NeutralFilterReport` reads back the effective values so the caller can
    /// choose between scene-linear pass-through and the inverse-sRGB linearization fallback.
    @discardableResult
    static func configureNeutralFilter(
        _ filter: CIRAWFilter,
        neutralChromaticity: CGPoint? = nil,
        orientationOverride: CGImagePropertyOrientation? = nil,
        headroomStops: Float = 0
    ) -> NeutralFilterReport {
        let rawFilter = filter
        let object = rawFilter as NSObject
        func responds(_ selector: String) -> Bool {
            object.responds(to: NSSelectorFromString(selector))
        }
        @discardableResult
        func apply(_ selector: String, _ body: () -> Void) -> Bool {
            guard responds(selector) else { return false }
            body()
            return true
        }
        func readBoost() -> Float? { responds("boostAmount") ? rawFilter.boostAmount : nil }
        func readLocalToneMap() -> Float? { responds("localToneMapAmount") ? rawFilter.localToneMapAmount : nil }
        func readExposure() -> Float? { responds("exposure") ? rawFilter.exposure : nil }
        func readBaseline() -> Float? { responds("baselineExposure") ? rawFilter.baselineExposure : nil }

        // Draft mode is not needed for a one-shot capture and is absent on newer CIRAWFilterImpl.
        apply("setDraftModeEnabled:") { rawFilter.isDraftModeEnabled = false }
        // Look & tone controls: neutralize everything Apple's SDR rendering applies.
        // BaselineExposure stays as captured from the DNG (do NOT force it to 0).
        apply("setShadowBias:") { rawFilter.shadowBias = 0 }
        apply("setBoostAmount:") { rawFilter.boostAmount = 0 }
        apply("setBoostShadowAmount:") { rawFilter.boostShadowAmount = 0 }
        apply("setLocalToneMapAmount:") { rawFilter.localToneMapAmount = 0 }
        apply("setContrastAmount:") { rawFilter.contrastAmount = 0 }
        apply("setDetailAmount:") { rawFilter.detailAmount = 0 }
        apply("setSharpnessAmount:") { rawFilter.sharpnessAmount = 0 }
        // Noise reduction & domain shaping are disabled: film grain / optical halation need
        // honest sensor data, and Apple's NR / gamut mapping / EDR all distort linear light.
        apply("setLuminanceNoiseReductionAmount:") { rawFilter.luminanceNoiseReductionAmount = 0 }
        apply("setColorNoiseReductionAmount:") { rawFilter.colorNoiseReductionAmount = 0 }
        apply("setExtendedDynamicRangeAmount:") { rawFilter.extendedDynamicRangeAmount = 0 }
        apply("setGamutMappingEnabled:") { rawFilter.isGamutMappingEnabled = false }
        // Optional deterministic sensor-buffer orientation (Stage 9B-Fix-1B2): the coordinator's
        // crop path passes `.up` so the linear texture is always the raw landscape sensor buffer
        // and `AspectCropper.captureCropGeometry` applies the single centered rotation + crop
        // identically in capture, Darkroom preview and export. `nil` leaves CIRAWFilter's default
        // (metadata) orientation intact for upright direct decoders (Process Zero, Film fallback).
        if let orientationOverride {
            apply("setOrientation:") { rawFilter.orientation = orientationOverride }
        }
        // White balance: keep the camera's as-shot neutral unless a valid override is supplied.
        if let neutralChromaticity,
           neutralChromaticity.x.isFinite, neutralChromaticity.y.isFinite,
           neutralChromaticity.x > 0.05, neutralChromaticity.x < 0.95,
           neutralChromaticity.y > 0.05, neutralChromaticity.y < 0.95 {
            apply("setNeutralChromaticity:") { rawFilter.neutralChromaticity = neutralChromaticity }
        }

        // Read back the effective look state. A missing getter falls back to what we just applied
        // (or the Apple default when the setter was unavailable too).
        let setBoost = responds("setBoostAmount:")
        let setLocalToneMap = responds("setLocalToneMapAmount:")
        let boost = readBoost() ?? (setBoost ? 0 : 1)
        let localToneMapSupported = responds("localToneMapAmount") || responds("setLocalToneMapAmount:")
        let localToneMap = readLocalToneMap() ?? (setLocalToneMap ? 0 : 1)
        let transfer = resolveDecodeTransfer(
            boostAmount: boost,
            localToneMapAmount: localToneMap,
            localToneMapSupported: localToneMapSupported
        )
        // Only the verified scene-linear branch decodes dark for highlight headroom; the
        // display-referred fallback keeps exposure at 0 (its SDR curve already maps [0, 1]).
        let headroom = transfer == .sceneLinear ? max(headroomStops.isFinite ? headroomStops : 0, 0) : 0
        let desiredExposure: Float = headroom > 0 ? -headroom : 0
        let setExposure = apply("setExposure:") { rawFilter.exposure = desiredExposure }
        let appliedExposure = readExposure() ?? (setExposure ? desiredExposure : 0)
        let baseline = readBaseline() ?? 0
        return NeutralFilterReport(
            boostAmount: boost,
            localToneMapAmount: localToneMap,
            localToneMapSupported: localToneMapSupported,
            appliedExposureStops: appliedExposure,
            appliedBaselineExposure: baseline,
            transfer: transfer,
            linearScale: linearScale(forAppliedExposureStops: appliedExposure)
        )
    }

    /// Decides whether a `CIRAWFilter` decode is scene-linear or fell back to Apple's
    /// display-referred SDR rendering. Pure so the policy is testable on every platform.
    static func resolveDecodeTransfer(
        boostAmount: Float,
        localToneMapAmount: Float,
        localToneMapSupported: Bool
    ) -> RawDecodeTransfer {
        let boostNeutral = boostAmount.isFinite && abs(boostAmount) <= 0.01
        let localToneNeutral = !localToneMapSupported
            || (localToneMapAmount.isFinite && abs(localToneMapAmount) <= 0.01)
        return boostNeutral && localToneNeutral ? .sceneLinear : .displayReferredInverseSRGB
    }

    /// Exact linear gain that cancels an applied dark exposure decode (`2^-stops`).
    static func linearScale(forAppliedExposureStops stops: Float) -> Float {
        guard stops.isFinite, abs(stops) > 1e-6 else { return 1 }
        let scale = pow(2.0, Double(-stops))
        return scale.isFinite ? Float(min(max(scale, 1e-4), 64.0)) : 1
    }

    // MARK: - Half-float conversion & sanitizing

    /// Sanitizes interleaved RGBA IEEE-754 binary16 pixels in place and reports exposure health.
    ///
    /// Non-finite and negative samples become `0`, values above `maximumLinearValue` are clamped,
    /// alpha becomes `1.0`, and the sanitized IEEE half bit patterns stay exactly what an
    /// `rgba16Float` `MTLTexture` expects (`bytesPerRow = width × 8`).
    @discardableResult
    static func sanitizeHalfFloatRGBAInPlace(
        _ bits: inout [UInt16],
        pixelCount: Int,
        maximumLinearValue: Float = RawDemosaic.maximumLinearRadiance
    ) -> LinearExposureHealth {
        guard pixelCount > 0, bits.count >= pixelCount * 4 else {
            return LinearExposureHealth(pixelCount: 0, meanLuma: 0, clippedFraction: 0, nonFiniteCount: 0)
        }
        let ceiling = max(maximumLinearValue, 1.0)
        var lumaSum: Double = 0
        var clippedCount = 0
        var nonFiniteCount = 0
        let oneBits = Float16(1.0).bitPattern
        for index in 0..<pixelCount {
            let offset = index * 4
            var rgb = SIMD3<Float>(0, 0, 0)
            for channel in 0..<3 {
                let raw = bits[offset + channel]
                if raw == 0 || raw == 0x8000 {
                    // Fast path: ±0.0 stays zero.
                    bits[offset + channel] = 0
                    continue
                }
                let value = Float(Float16(bitPattern: raw))
                let sanitized: Float
                if value.isFinite {
                    sanitized = min(max(value, 0), ceiling)
                } else {
                    // +Inf (blown decode) clamps to the ceiling; NaN / -Inf become black.
                    sanitized = value > 0 ? ceiling : 0
                    nonFiniteCount += 1
                }
                bits[offset + channel] = Float16(sanitized).bitPattern
                rgb[channel] = sanitized
            }
            bits[offset + 3] = oneBits
            let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
            lumaSum += Double(luma)
            if luma > clippedLumaThreshold {
                clippedCount += 1
            }
        }
        let count = Double(pixelCount)
        return LinearExposureHealth(
            pixelCount: pixelCount,
            meanLuma: Float(lumaSum / count),
            clippedFraction: Float(Double(clippedCount) / count),
            nonFiniteCount: nonFiniteCount
        )
    }

    /// Converts decoded half-float RGBA samples into sanitized **scene-linear** half bits and
    /// reports exposure health.
    ///
    /// * `.sceneLinear`: samples are already linear light; multiply by `linearScale` (undoes the
    ///   `-3 EV` headroom decode) and clamp.
    /// * `.displayReferredInverseSRGB`: samples are display-encoded sRGB; apply the exact inverse
    ///   sRGB EOTF (+ highlight-shoulder inversion above 1.0) exactly once so the film pipeline
    ///   never sees a double gamma or lifted display-black pedestal.
    @discardableResult
    static func convertDecodedHalfFloatRGBAInPlace(
        _ bits: inout [UInt16],
        pixelCount: Int,
        transfer: RawDecodeTransfer,
        linearScale: Float = 1,
        maximumLinearValue: Float = RawDemosaic.maximumLinearRadiance
    ) -> LinearExposureHealth {
        guard pixelCount > 0, bits.count >= pixelCount * 4 else {
            return LinearExposureHealth(pixelCount: 0, meanLuma: 0, clippedFraction: 0, nonFiniteCount: 0)
        }
        let ceiling = max(maximumLinearValue, 1.0)
        let scale = linearScale.isFinite && linearScale > 0 ? linearScale : 1
        var lumaSum: Double = 0
        var clippedCount = 0
        var nonFiniteCount = 0
        let oneBits = Float16(1.0).bitPattern
        for index in 0..<pixelCount {
            let offset = index * 4
            var rgb = SIMD3<Float>(0, 0, 0)
            for channel in 0..<3 {
                let raw = bits[offset + channel]
                if raw == 0 || raw == 0x8000 {
                    bits[offset + channel] = 0
                    continue
                }
                let value = Float(Float16(bitPattern: raw))
                var linear: Float
                if value.isFinite {
                    switch transfer {
                    case .sceneLinear:
                        linear = value * scale
                    case .displayReferredInverseSRGB:
                        let encoded = min(max(value, 0), 100)
                        let decoded = srgbEOTFExtended(encoded)
                        linear = (decoded > 1.0 ? invertHighlightShoulder(decoded) : decoded) * scale
                    }
                    linear = min(max(linear, 0), ceiling)
                } else {
                    linear = value > 0 ? ceiling : 0
                    nonFiniteCount += 1
                }
                bits[offset + channel] = Float16(linear).bitPattern
                rgb[channel] = linear
            }
            bits[offset + 3] = oneBits
            let luma = 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z
            lumaSum += Double(luma)
            if luma > clippedLumaThreshold {
                clippedCount += 1
            }
        }
        let count = Double(pixelCount)
        return LinearExposureHealth(
            pixelCount: pixelCount,
            meanLuma: Float(lumaSum / count),
            clippedFraction: Float(Double(clippedCount) / count),
            nonFiniteCount: nonFiniteCount
        )
    }

    /// Packs a float into sanitized IEEE-754 binary16 bits (non-finite / negative → 0).
    static func halfBits(_ value: Float, maximumLinearValue: Float = RawDemosaic.maximumLinearRadiance) -> UInt16 {
        guard value.isFinite else {
            return value > 0 ? Float16(max(maximumLinearValue, 1.0)).bitPattern : 0
        }
        return Float16(min(max(value, 0), max(maximumLinearValue, 1.0))).bitPattern
    }

    /// Creates an `rgba16Float` shared texture and uploads tightly packed half-float RGBA pixels.
    static func makeHalfFloatTexture(
        bits: [UInt16],
        width: Int,
        height: Int,
        device: MTLDevice
    ) throws -> MTLTexture {
        guard width > 0, height > 0, bits.count == width * height * 4 else {
            throw RawDemosaicError.textureCreationFailed
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RawDemosaicError.textureCreationFailed
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let rowBytes = width * 4 * MemoryLayout<UInt16>.stride
        let copied: Bool = bits.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: rowBytes)
            return true
        }
        guard copied else {
            throw RawDemosaicError.textureCreationFailed
        }
        return texture
    }

    // MARK: - HEIF / JPEG fallback decode

    /// Fallback path for HEIF / JPEG captures and Darkroom imports (ProRAW-free photos).
    ///
    /// Non-identity EXIF orientations (common in Photos library HEIC / JPEG imports) are baked in
    /// through ImageIO's full-resolution transforming thumbnail path so the linear texture is
    /// upright and shares the orientation of the Photos preview.
    static func linearFromEncodedImage(data: Data, device: MTLDevice) throws -> MTLTexture {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw RawDemosaicError.imageDecodeFailed
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let sourceWidth = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let sourceHeight = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        var decoded: CGImage?
        if orientation != 1, sourceWidth > 0, sourceHeight > 0 {
            let uprightOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(sourceWidth, sourceHeight)
            ]
            decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, uprightOptions as CFDictionary)
        }
        if decoded == nil {
            decoded = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image = decoded else {
            throw RawDemosaicError.imageDecodeFailed
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw RawDemosaicError.imageDecodeFailed
        }
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw RawDemosaicError.imageDecodeFailed
        }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw RawDemosaicError.textureCreationFailed
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )

        // Canonical 8-bit sRGB RGBA context: `byteOrder32Big | premultipliedLast` (R, G, B, A in
        // memory) with a 64-byte aligned `bytesPerRow`. Each row is read back using that exact
        // stride, then the pixel is converted with the exact inverse sRGB EOTF into linear light
        // in [0, 1]. The 8-bit path is used unconditionally because it is bit-exact across
        // Simulator and device; float-component sRGB bitmaps are avoided for portability.
        guard let encoded = drawSRGB8BitPixels(image: image, width: width, height: height, colorSpace: sRGB) else {
            throw RawDemosaicError.imageDecodeFailed
        }
        var pixels = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            let offset = index * 4
            pixels[offset] = inverseDisplayTransfer(Float(encoded[offset]) / 255.0)
            pixels[offset + 1] = inverseDisplayTransfer(Float(encoded[offset + 1]) / 255.0)
            pixels[offset + 2] = inverseDisplayTransfer(Float(encoded[offset + 2]) / 255.0)
            pixels[offset + 3] = 1.0
        }
        let copied = writeFloatTexture(
            texture,
            pixels: pixels,
            region: region,
            bytesPerRow: width * 4 * MemoryLayout<Float>.stride
        )
        guard copied else {
            throw RawDemosaicError.textureCreationFailed
        }
        return texture
    }

    /// 64-byte aligned row stride for 8-bit RGBA pixels.
    static func alignedRowBytes(width: Int, bytesPerPixel: Int, alignment: Int = 64) -> Int {
        let raw = max(width, 1) * max(bytesPerPixel, 1)
        let align = max(alignment, 1)
        return ((raw + align - 1) / align) * align
    }

    /// Draws `image` into an sRGB 8-bit RGBA context (`byteOrder32Big | premultipliedLast`) with
    /// a 64-byte aligned stride and returns tightly packed RGBA bytes (length `width * height * 4`).
    static func drawSRGB8BitPixels(
        image: CGImage,
        width: Int,
        height: Int,
        colorSpace: CGColorSpace
    ) -> [UInt8]? {
        let rowBytes = alignedRowBytes(width: width, bytesPerPixel: 4)
        var canvas = [UInt8](repeating: 0, count: rowBytes * height)
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drew: Bool = canvas.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: rowBytes,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drew else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let sourceStart = y * rowBytes
            let targetStart = y * width * 4
            for x in 0..<(width * 4) {
                pixels[targetStart + x] = canvas[sourceStart + x]
            }
        }
        return pixels
    }

    private static func writeFloatTexture(
        _ texture: MTLTexture,
        pixels: [Float],
        region: MTLRegion,
        bytesPerRow: Int
    ) -> Bool {
        pixels.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: bytesPerRow)
            return true
        }
    }

    // MARK: Transfer functions (mirror ref_film_v2.srgb_eotf / extend_sensor_clip)

    /// Exact inverse sRGB EOTF for display-encoded values in `[0, 1]` (ref_film_v2.srgb_eotf).
    static func srgbEOTF(_ encoded: Float) -> Float {
        guard encoded.isFinite else { return encoded > 0 ? 1 : 0 }
        let e = min(max(encoded, 0.0), 1.0)
        if e <= 0.04045 {
            return e / 12.92
        }
        return Float(pow(Double((e + 0.055) / 1.055), 2.4))
    }

    /// Extended inverse sRGB EOTF for HDR display-referred encodings above 1.0.
    static func srgbEOTFExtended(_ encoded: Float) -> Float {
        guard encoded.isFinite else { return encoded > 0 ? 1 : 0 }
        if encoded <= 1.0 {
            return srgbEOTF(encoded)
        }
        let e = min(encoded, 100.0)
        return Float(pow(Double((e + 0.055) / 1.055), 2.4))
    }

    /// Inverse of the smooth rational highlight shoulder (`extend_sensor_clip` / `filmExtendSensorClip`).
    ///
    /// Recovers the pre-compression magnitude for a linear value compressed above `clipLevel`:
    /// `x = c + L·(y−c) / (L − (y−c))`, matching the Python reference asymptote at `c + L`.
    static func invertHighlightShoulder(
        _ value: Float,
        clipLevel: Float = 1.0,
        headroom: Float = 16.0
    ) -> Float {
        guard value > clipLevel else { return value }
        let bigL = max(headroom, 1e-6)
        let delta = min(value - clipLevel, bigL * 0.999)
        return clipLevel + bigL * delta / (bigL - delta)
    }

    private static func inverseDisplayTransfer(_ encoded: Float) -> Float {
        let linear = srgbEOTFExtended(encoded)
        if linear > 1.0 {
            return invertHighlightShoulder(linear)
        }
        return linear
    }
}
