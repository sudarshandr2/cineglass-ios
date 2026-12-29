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

/// Look state reported by a `CIRAWFilter` decode.
///
/// The Film V2 pipeline consumes **scene-linear** light (mid-gray ≈ 0.18). Apple's RAW filter
/// only produces that response when every look control is neutralized (`boostAmount = 0`,
/// `boostShadowAmount = 0`, `localToneMapAmount = 0`). When a control cannot be neutralized,
/// the filter falls back to its default **display-referred SDR** rendering. `RawDemosaic`
/// selects the Core Image render destination from this transfer: confirmed-neutral output is
/// rendered into a **linear sRGB** destination (the `RGBAh` bitmap is already scene-linear and
/// must not be inverse-EOTF'd again), while an unconfirmed display-referred decode is rendered
/// into an **sRGB** destination (the `RGBAh` bitmap is sRGB-encoded) and linearized exactly once
/// with the inverse sRGB EOTF. This enum also gates the `-3 EV` / ×8 headroom decode to the
/// confirmed scene-linear branch so a baked-in tone curve is never amplified.
enum RawDecodeTransfer: String, Sendable, Equatable {
    /// Neutral look controls verified: Core Image output is scene-linear light.
    case sceneLinear
    /// Look controls could not all be neutralized: the filter's display-referred SDR look is
    /// rendered into an sRGB destination (sRGB-encoded RGBAh) and inverse-EOTF'd exactly once.
    case displayReferredInverseSRGB
}

/// Read-back report of the neutral `CIRAWFilter` configuration actually applied by the OS.
struct NeutralFilterReport: Sendable, Equatable {
    /// Effective global tone-curve amount after configuration (`0` = linear response).
    let boostAmount: Float
    /// Effective shadow-boost amount after configuration (`0` = disabled).
    let boostShadowAmount: Float
    /// Effective local tone-map amount after configuration (`0` = disabled).
    let localToneMapAmount: Float
    /// Whether the local tone-map amount was readable and thus confirmed by the filter.
    let localToneMapSupported: Bool
    /// Exposure stops actually applied by the filter (negative headroom decode, or `0`).
    let appliedExposureStops: Float
    /// Baseline exposure read back from the filter (as-shot DNG value, preserved).
    let appliedBaselineExposure: Float
    /// Transfer function of the rendered output.
    let transfer: RawDecodeTransfer
    /// Linear scale that restores the headroom decode back to physical scene units.
    let linearScale: Float
    /// Resolved KVC keys (public property or resolved `input*` alias) applied through the helper.
    let appliedKeys: [String]
    /// Requested control keys whose property selector and `input*` aliases were all absent.
    let skippedKeys: [String]

    init(
        boostAmount: Float,
        boostShadowAmount: Float = 0,
        localToneMapAmount: Float,
        localToneMapSupported: Bool,
        appliedExposureStops: Float,
        appliedBaselineExposure: Float,
        transfer: RawDecodeTransfer,
        linearScale: Float,
        appliedKeys: [String] = [],
        skippedKeys: [String] = []
    ) {
        self.boostAmount = boostAmount
        self.boostShadowAmount = boostShadowAmount
        self.localToneMapAmount = localToneMapAmount
        self.localToneMapSupported = localToneMapSupported
        self.appliedExposureStops = appliedExposureStops
        self.appliedBaselineExposure = appliedBaselineExposure
        self.transfer = transfer
        self.linearScale = linearScale
        self.appliedKeys = appliedKeys
        self.skippedKeys = skippedKeys
    }
}

/// Film V2 Step 1 — RAW demosaic / linear sRGB input decode.
///
/// Stage 9A P0 forensic hardening (Stage 9C-Fix parity pass):
/// * **Neutral `CIRAWFilter`**: every look/tone/NR/sharpening control is explicitly switched off
///   through the runtime-selector-checked `RAWFilterAccess` helper (`boostAmount`,
///   `boostShadowAmount`, `localToneMapAmount`, `contrastAmount`, `detailAmount`,
///   `sharpnessAmount`, luminance/chroma NR, gamut mapping, EDR). Each control resolves the public
///   `CIRAWFilter` property selector first (checked with `responds(to:)`) and falls back to the
///   CIFilter `input*` KVC alias (`inputBoost`, `inputBoostShadowAmount`,
///   `inputLocalToneMapAmount`, `inputEV`, `inputBias`, `inputDisableGamutMap`, `inputDraftMode`,
///   `inputImageOrientation`, ...). `CIRAWFilterImpl` revisions (iOS 27.0.1 / iPhone18,2) omit the
///   public property selectors, so skipping without the `input*` fallback left Apple's default
///   display tone curve active on Bayer RAW (`boostAmount = 1.0`); every applied/skipped key is
///   reported in `raw:decode` `applied=[...] skipped=[...]`. Neutral, confirmed `boost = 0`,
///   `boostShadow = 0`, `localToneMap = 0` decodes to **scene-linear** light where a neutral
///   mid-gray lands near `0.18`. The DNG's as-shot `BaselineExposure` is preserved (zeroing it
///   decodes the scene dark and pushes the film auto-exposure to lift the noise floor), and only
///   the confirmed scene-linear branch runs `-3 EV` dark so highlights above the filter's `1.0`
///   output cap survive, restored with an exact `×8` linear gain after readback. As-shot white
///   balance is preserved unless a valid override is supplied.
/// * **Verified transfer function**: `boost`, `boostShadow` and local tone-map values are read
///   back and logged. A confirmed-neutral decode renders scene-linear `RGBAh` into the linear sRGB
///   destination and is never inverse-EOTF'd again. If any of the three cannot be confirmed zero
///   (e.g. an implementation missing both property and `input*` access), the output is Apple's
///   display-referred SDR rendering (gamma-encoded pixels when boost > 0); the decoder then skips
///   the headroom decode/scale and applies exactly one inverse sRGB EOTF in linear light.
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
    /// The filter output is color-managed by Core Image into the destination matching the
    /// verified transfer:
    /// * neutral look controls verified (`boost = 0`, `boostShadow = 0`, `localToneMap = 0`) →
    ///   render into a **linear sRGB** destination so `RGBAh` is scene-linear, restore the
    ///   `-3 EV` headroom decode with an exact `×8` linear gain after readback (no clipping at
    ///   1.0, no gamma change), and apply no inverse EOTF;
    /// * look controls could not be neutralized → render into an **sRGB** destination so `RGBAh`
    ///   is sRGB-encoded display-referred output, keep `exposure = 0` / `linearScale = 1`, and
    ///   apply the inverse sRGB EOTF exactly once in `convertDecodedHalfFloatRGBAInPlace`.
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
            // Render into the destination matching the verified transfer: linear sRGB for a
            // confirmed-neutral decode (scene-linear RGBAh, no inverse EOTF afterwards) or sRGB
            // for a display-referred decode (sRGB-encoded RGBAh, inverse-EOTF'd exactly once).
            let transfer = Self.transferForLinearRGBAh(report)
            guard let workingSpace = CGColorSpace(name: CGColorSpace.linearSRGB),
                  let destinationSpace = Self.renderDestinationColorSpace(for: transfer) else {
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
            transfer: Self.transferForLinearRGBAh(rendered.report),
            linearScale: rendered.report.linearScale,
            maximumLinearValue: maximumLinearRadiance
        )
        AppSessionLogger.shared.log(
            .capture,
            "raw:decode \(rendered.width)x\(rendered.height) transfer=\(Self.transferForLinearRGBAh(rendered.report).rawValue) look=\(rendered.report.transfer.rawValue) boost=\(String(format: "%.3f", rendered.report.boostAmount)) boostShadow=\(String(format: "%.3f", rendered.report.boostShadowAmount)) ltm=\(String(format: "%.3f", rendered.report.localToneMapAmount)) ltmSupported=\(rendered.report.localToneMapSupported) exposure=\(String(format: "%.2f", rendered.report.appliedExposureStops)) scale=\(String(format: "%.2f", rendered.report.linearScale)) baseline=\(String(format: "%.3f", rendered.report.appliedBaselineExposure)) applied=[\(rendered.report.appliedKeys.joined(separator: ","))] skipped=[\(rendered.report.skippedKeys.joined(separator: ","))] meanLuma=\(String(format: "%.4f", health.meanLuma)) clipped=\(String(format: "%.3f", health.clippedFraction))"
        )
        let texture = try makeHalfFloatTexture(
            bits: rendered.bits,
            width: rendered.width,
            height: rendered.height,
            device: device
        )
        return (texture, health)
    }

    /// Runtime-selector-checked KVC access to version-dependent `CIRAWFilter` properties.
    ///
    /// `CIRAWFilterImpl` revisions (iOS 27.0.1 / iPhone18,2) omit the public `CIRAWFilter` property
    /// selectors that the SDK declares (`setBoostAmount:`, `setBoostShadowAmount:`, ...), so a
    /// direct Swift property access crashes with `doesNotRecognizeSelector:` (SIGABRT). The same
    /// implementation exposes its parameters through CIFilter's `input*` KVC keys
    /// (`inputBoost`, `inputBoostShadowAmount`, `inputLocalToneMapAmount`, `inputEV`,
    /// `inputBaselineExposure`, `inputBias`, `inputDisableGamutMap`, `inputDraftMode`,
    /// `inputImageOrientation`, `inputNeutralChromaticityX`/`Y`, ...). Skipping the public selector
    /// without resolving the `input*` alias leaves Apple's default display tone curve active on
    /// Bayer RAW (`boostAmount = 1.0`), which is the milky-shadow regression.
    ///
    /// Every optional/version-dependent write and read routes through this helper, which resolves
    /// the public property selector first and falls back to the CIFilter `input*` key, checking
    /// runtime selectors / `inputKeys` before KVC `setValue(_:forKey:)` / `value(forKey:)`, and
    /// records the exact keys applied or skipped for `raw:decode` telemetry.
    struct RAWFilterAccess {
        let object: NSObject
        private(set) var applied: [String] = []
        private(set) var skipped: [String] = []

        /// One resolved KVC path: the KVC key, its runtime setter, and whether it is a CIFilter
        /// `input*` alias.
        struct WritePath: Equatable, Sendable {
            let key: String
            let setterSelector: String
            let isInputKey: Bool
        }

        init(_ object: NSObject) {
            self.object = object
        }

        /// KVC setter selector name for a property key (`boostAmount` → `setBoostAmount:`).
        static func setterSelector(for key: String) -> String {
            "set\(key.prefix(1).uppercased())\(key.dropFirst()):"
        }

        /// CIFilter `input*` KVC aliases for a public `CIRAWFilter` property.
        ///
        /// `CIRAWFilterImpl` stores raw parameters under these keys. Public property names often
        /// differ (`exposure` → `inputEV`, `shadowBias` → `inputBias`, `gamutMappingEnabled` →
        /// inverted `inputDisableGamutMap`, `draftModeEnabled` → `inputDraftMode`, `orientation`
        /// → `inputImageOrientation`).
        static func inputKeyCandidates(for key: String) -> [String] {
            switch key {
            case "baselineExposure": return ["inputBaselineExposure"]
            case "shadowBias": return ["inputBias"]
            case "boostAmount": return ["inputBoost"]
            case "boostShadowAmount": return ["inputBoostShadowAmount"]
            case "localToneMapAmount": return ["inputLocalToneMapAmount"]
            case "contrastAmount": return ["inputContrastAmount"]
            case "detailAmount": return ["inputDetailAmount"]
            case "sharpnessAmount": return ["inputSharpnessAmount"]
            case "luminanceNoiseReductionAmount": return ["inputLuminanceNoiseReductionAmount"]
            case "colorNoiseReductionAmount": return ["inputColorNoiseReductionAmount"]
            case "extendedDynamicRangeAmount": return ["inputExtendedDynamicRangeAmount", "inputEnableEDRMode"]
            case "exposure": return ["inputEV", "inputExposure"]
            case "orientation": return ["inputImageOrientation"]
            case "scaleFactor": return ["inputScaleFactor"]
            default:
                return ["input\(key.prefix(1).uppercased())\(key.dropFirst())"]
            }
        }

        /// Candidate boolean write paths including inverted CIFilter keys
        /// (`gamutMappingEnabled = false` → `inputDisableGamutMap = true`).
        static func boolWritePaths(for key: String) -> [(path: WritePath, inverted: Bool)] {
            var paths: [(path: WritePath, inverted: Bool)] = [
                (
                    WritePath(
                        key: key,
                        setterSelector: setterSelector(for: key),
                        isInputKey: false
                    ),
                    false
                )
            ]
            switch key {
            case "draftModeEnabled":
                paths.append((
                    path: WritePath(key: "inputDraftMode", setterSelector: "setInputDraftMode:", isInputKey: true),
                    inverted: false
                ))
            case "gamutMappingEnabled":
                paths.append((
                    path: WritePath(key: "inputDisableGamutMap", setterSelector: "setInputDisableGamutMap:", isInputKey: true),
                    inverted: true
                ))
                paths.append((
                    path: WritePath(key: "inputGamutMappingEnabled", setterSelector: "setInputGamutMappingEnabled:", isInputKey: true),
                    inverted: false
                ))
            default:
                break
            }
            return paths
        }

        /// `true` when the runtime object responds to the exact selector.
        func responds(to selector: String) -> Bool {
            object.responds(to: NSSelectorFromString(selector))
        }

        /// Input keys advertised by a `CIFilter` (safe KVC domain even when a getter selector is
        /// resolved dynamically through CIFilter's attribute dictionary).
        private var listedInputKeys: Set<String> {
            guard let filter = object as? CIFilter else { return [] }
            var keys = Set<String>(filter.inputKeys)
            keys.formUnion(filter.attributes.keys)
            return keys
        }

        /// Write paths for a floating-point control, property selector first then `input*` alias.
        func writePaths(for key: String) -> [WritePath] {
            var paths = [
                WritePath(
                    key: key,
                    setterSelector: Self.setterSelector(for: key),
                    isInputKey: false
                )
            ]
            for alias in Self.inputKeyCandidates(for: key) {
                paths.append(
                    WritePath(
                        key: alias,
                        setterSelector: Self.setterSelector(for: alias),
                        isInputKey: true
                    )
                )
            }
            return paths
        }

        private func canWrite(_ path: WritePath) -> Bool {
            if responds(to: path.setterSelector) { return true }
            return path.isInputKey && listedInputKeys.contains(path.key)
        }

        /// Resolves the concrete KVC path used to write `key` on this runtime object.
        func resolvedWritePath(for key: String) -> WritePath? {
            writePaths(for: key).first(where: canWrite)
        }

        private func canRead(_ key: String, isInputKey: Bool) -> Bool {
            if responds(to: key) { return true }
            let capitalized = key.prefix(1).uppercased() + key.dropFirst()
            if responds(to: "is\(capitalized)") { return true }
            return isInputKey && listedInputKeys.contains(key)
        }

        /// Resolves the concrete KVC key used to read `key` on this runtime object.
        func resolvedReadKey(for key: String) -> String? {
            let candidates = [key] + Self.inputKeyCandidates(for: key)
            for (index, candidate) in candidates.enumerated()
            where canRead(candidate, isInputKey: index > 0) {
                return candidate
            }
            return nil
        }

        /// Records `key` as applied only when the runtime object responds to `selector`.
        @discardableResult
        mutating func guardSelector(_ selector: String, forKey key: String) -> Bool {
            guard responds(to: selector) else {
                skipped.append(key)
                return false
            }
            applied.append(key)
            return true
        }

        /// Writes a floating-point property through KVC only when a runtime property setter or
        /// CIFilter `input*` key exists.
        @discardableResult
        mutating func setFloat(
            _ value: Float,
            forKey key: String,
            setterSelector: String? = nil
        ) -> Bool {
            let paths = writePaths(for: key)
            for (index, path) in paths.enumerated() {
                let selector = index == 0 ? (setterSelector ?? path.setterSelector) : path.setterSelector
                let accessible = responds(to: selector)
                    || (path.isInputKey && listedInputKeys.contains(path.key))
                guard accessible else { continue }
                object.setValue(NSNumber(value: value), forKey: path.key)
                applied.append(path.key)
                return true
            }
            skipped.append(key)
            return false
        }

        /// Writes a boolean property through KVC only when a runtime property setter or
        /// CIFilter `input*` key exists (inverting `inputDisableGamutMap` when needed).
        @discardableResult
        mutating func setBool(
            _ value: Bool,
            forKey key: String,
            setterSelector: String
        ) -> Bool {
            let paths = Self.boolWritePaths(for: key)
            for (index, entry) in paths.enumerated() {
                let selector = index == 0 ? setterSelector : entry.path.setterSelector
                let accessible = responds(to: selector)
                    || (entry.path.isInputKey && listedInputKeys.contains(entry.path.key))
                guard accessible else { continue }
                let written = entry.inverted ? !value : value
                object.setValue(NSNumber(value: written), forKey: entry.path.key)
                applied.append(entry.path.key)
                return true
            }
            skipped.append(key)
            return false
        }

        /// Reads a floating-point property through KVC from the property getter or `input*` alias.
        func float(forKey key: String, getterSelector: String? = nil) -> Float? {
            let candidates = [key] + Self.inputKeyCandidates(for: key)
            for (index, candidate) in candidates.enumerated() {
                let selector = index == 0 ? (getterSelector ?? candidate) : candidate
                let capitalized = candidate.prefix(1).uppercased() + candidate.dropFirst()
                let accessible = responds(to: selector)
                    || responds(to: "is\(capitalized)")
                    || (index > 0 && listedInputKeys.contains(candidate))
                guard accessible else { continue }
                if let number = object.value(forKey: candidate) as? NSNumber {
                    return number.floatValue
                }
            }
            return nil
        }

        /// Writes the sensor-buffer orientation via the public property or `inputImageOrientation`
        /// / `inputIgnoreOrientation` CIFilter keys.
        @discardableResult
        mutating func setOrientation(_ orientation: CGImagePropertyOrientation) -> Bool {
            if responds(to: "setOrientation:") {
                object.setValue(NSNumber(value: orientation.rawValue), forKey: "orientation")
                applied.append("orientation")
                return true
            }
            if responds(to: "setInputImageOrientation:")
                || listedInputKeys.contains("inputImageOrientation") {
                object.setValue(NSNumber(value: orientation.rawValue), forKey: "inputImageOrientation")
                applied.append("inputImageOrientation")
                return true
            }
            // `.up` keeps the raw sensor buffer; ignoring metadata orientation does the same on
            // implementations that only expose the legacy `inputIgnoreOrientation` switch.
            if orientation == .up,
               responds(to: "setInputIgnoreOrientation:")
                || listedInputKeys.contains("inputIgnoreOrientation") {
                object.setValue(NSNumber(value: true), forKey: "inputIgnoreOrientation")
                applied.append("inputIgnoreOrientation")
                return true
            }
            skipped.append("orientation")
            return false
        }

        /// Writes the as-shot / override neutral chromaticity via the public `CGPoint` property
        /// or the `inputNeutralChromaticityX` / `Y` CIFilter keys.
        @discardableResult
        mutating func setNeutralChromaticity(
            _ point: CGPoint,
            directPropertySetter: ((CGPoint) -> Void)? = nil
        ) -> Bool {
            if responds(to: "setNeutralChromaticity:") {
                guard let directPropertySetter else {
                    skipped.append("neutralChromaticity")
                    return false
                }
                directPropertySetter(point)
                applied.append("neutralChromaticity")
                return true
            }
            let listed = listedInputKeys
            let canX = responds(to: "setInputNeutralChromaticityX:")
                || listed.contains("inputNeutralChromaticityX")
            let canY = responds(to: "setInputNeutralChromaticityY:")
                || listed.contains("inputNeutralChromaticityY")
            if canX && canY {
                object.setValue(NSNumber(value: Float(point.x)), forKey: "inputNeutralChromaticityX")
                object.setValue(NSNumber(value: Float(point.y)), forKey: "inputNeutralChromaticityY")
                applied.append("inputNeutralChromaticityX")
                applied.append("inputNeutralChromaticityY")
                return true
            }
            skipped.append("neutralChromaticity")
            return false
        }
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
    /// Every optional/version-dependent control write and read goes through `RAWFilterAccess`
    /// (public property selector first, then the CIFilter `input*` KVC alias; runtime
    /// `responds(to:)` / `inputKeys` check before KVC `setValue(_:forKey:)` / `value(forKey:)`),
    /// so an omitted selector on a newer `CIRAWFilterImpl` (iOS 27.0.1) resolves to its `input*`
    /// key instead of crashing with `doesNotRecognizeSelector:` or leaving the default tone curve
    /// active. The returned `NeutralFilterReport` reads back the effective values and lists the
    /// exact `applied` / `skipped` keys for telemetry, and decides whether the `-3 EV` headroom
    /// decode can be applied. Confirmed-neutral renders scene-linear `RGBAh`; unconfirmed look
    /// controls are display-referred and receive exactly one inverse sRGB EOTF after readback.
    @discardableResult
    static func configureNeutralFilter(
        _ filter: CIRAWFilter,
        neutralChromaticity: CGPoint? = nil,
        orientationOverride: CGImagePropertyOrientation? = nil,
        headroomStops: Float = 0
    ) -> NeutralFilterReport {
        var access = RAWFilterAccess(filter)
        return configureNeutralControls(
            access: &access,
            neutralChromaticity: neutralChromaticity,
            orientationOverride: orientationOverride,
            headroomStops: headroomStops,
            directChromaticitySetter: { filter.neutralChromaticity = $0 }
        )
    }

    /// Selector- and `input*`-alias-aware neutralization core shared by `configureNeutralFilter`
    /// and deterministic tests (stub `NSObject`s mimic `CIRAWFilterImpl` exposing only
    /// `inputBoost` / `inputBoostShadowAmount` / `inputLocalToneMapAmount` / `inputEV` ... keys,
    /// or the public `CIRAWFilter` property selectors).
    @discardableResult
    static func configureNeutralControls(
        access: inout RAWFilterAccess,
        neutralChromaticity: CGPoint? = nil,
        orientationOverride: CGImagePropertyOrientation? = nil,
        headroomStops: Float = 0,
        directChromaticitySetter: ((CGPoint) -> Void)? = nil
    ) -> NeutralFilterReport {
        // Draft mode is absent on newer CIRAWFilterImpl revisions; every optional look/tone/NR/
        // sharpening control goes through the selector-checked KVC helper (public property
        // selector first, CIFilter `input*` alias fallback), so a missing selector is skipped
        // rather than leaving Apple's display tone curve baked into the decode.
        access.setBool(false, forKey: "draftModeEnabled", setterSelector: "setDraftModeEnabled:")
        // BaselineExposure stays as captured from the DNG (do NOT force it to 0).
        access.setFloat(0, forKey: "shadowBias")
        access.setFloat(0, forKey: "boostAmount")
        access.setFloat(0, forKey: "boostShadowAmount")
        access.setFloat(0, forKey: "localToneMapAmount")
        access.setFloat(0, forKey: "contrastAmount")
        access.setFloat(0, forKey: "detailAmount")
        access.setFloat(0, forKey: "sharpnessAmount")
        access.setFloat(0, forKey: "luminanceNoiseReductionAmount")
        access.setFloat(0, forKey: "colorNoiseReductionAmount")
        access.setFloat(0, forKey: "extendedDynamicRangeAmount")
        access.setBool(false, forKey: "gamutMappingEnabled", setterSelector: "setGamutMappingEnabled:")
        // Optional deterministic sensor-buffer orientation (Stage 9B-Fix-1B2): the coordinator's
        // crop path passes `.up` so the linear texture is always the raw landscape sensor buffer
        // and `AspectCropper.captureCropGeometry` applies the single centered rotation + crop
        // identically in capture, Darkroom preview and export. `nil` leaves CIRAWFilter's default
        // (metadata) orientation intact for upright direct decoders (Process Zero, Film fallback).
        if let orientationOverride {
            access.setOrientation(orientationOverride)
        }
        // White balance: keep the camera's as-shot neutral unless a valid override is supplied.
        if let neutralChromaticity,
           neutralChromaticity.x.isFinite, neutralChromaticity.y.isFinite,
           neutralChromaticity.x > 0.05, neutralChromaticity.x < 0.95,
           neutralChromaticity.y > 0.05, neutralChromaticity.y < 0.95 {
            access.setNeutralChromaticity(neutralChromaticity, directPropertySetter: directChromaticitySetter)
        }

        // Read back the effective look state through the same alias-aware helper. A missing
        // getter cannot prove neutrality, so every unconfirmed control falls back to the
        // non-neutral default (1.0), which also gates off the headroom decode.
        let boost = access.float(forKey: "boostAmount") ?? 1.0
        let boostShadow = access.float(forKey: "boostShadowAmount") ?? 1.0
        let localToneMapReadback = access.float(forKey: "localToneMapAmount")
        let localToneMapSupported = localToneMapReadback != nil
        let localToneMap = localToneMapReadback ?? 1.0
        let transfer = resolveDecodeTransfer(
            boostAmount: boost,
            boostShadowAmount: boostShadow,
            localToneMapAmount: localToneMap,
            localToneMapSupported: localToneMapSupported
        )
        // Only the verified scene-linear branch (boost == 0, boostShadow == 0, localToneMap == 0
        // all confirmed by readback) decodes dark for highlight headroom; the display-referred
        // fallback keeps exposure at 0 and scale at 1 so a baked-in tone curve can never be
        // amplified x8 into a milky shadow pedestal.
        let headroom = transfer == .sceneLinear ? max(headroomStops.isFinite ? headroomStops : 0, 0) : 0
        let desiredExposure: Float = headroom > 0 ? -headroom : 0
        let exposureApplied = access.setFloat(desiredExposure, forKey: "exposure")
        let exposureReadback = access.float(forKey: "exposure")
            ?? (exposureApplied ? desiredExposure : 0)
        let appliedExposure = transfer == .sceneLinear ? exposureReadback : 0
        let baseline = access.float(forKey: "baselineExposure") ?? 0
        return NeutralFilterReport(
            boostAmount: boost,
            boostShadowAmount: boostShadow,
            localToneMapAmount: localToneMap,
            localToneMapSupported: localToneMapSupported,
            appliedExposureStops: appliedExposure,
            appliedBaselineExposure: baseline,
            transfer: transfer,
            linearScale: linearScale(forAppliedExposureStops: appliedExposure),
            appliedKeys: access.applied,
            skippedKeys: access.skipped
        )
    }

    /// Core Image render destination color space for a verified transfer: linear sRGB for
    /// confirmed scene-linear decodes, sRGB for display-referred decodes whose RGBAh pixels will
    /// receive exactly one inverse sRGB EOTF.
    static func renderDestinationColorSpace(for transfer: RawDecodeTransfer) -> CGColorSpace? {
        CGColorSpace(name: transfer == .sceneLinear ? CGColorSpace.linearSRGB : CGColorSpace.sRGB)
    }

    /// Transfer policy for the rendered `RGBAh` pixels. Only a neutral filter (boost = 0,
    /// boostShadow = 0, local tone map = 0 all confirmed) produces scene-linear RGBAh rendered
    /// into the linear destination; when any look control could not be neutralized (e.g. an OS
    /// build that omits both public selectors and `input*` keys), the filter output is
    /// display-referred, rendered into an sRGB destination, and gets exactly one inverse sRGB
    /// EOTF in `convertDecodedHalfFloatRGBAInPlace` — never a second pass on scene-linear pixels.
    nonisolated static func transferForLinearRGBAh(_ report: NeutralFilterReport) -> RawDecodeTransfer {
        resolveDecodeTransfer(
            boostAmount: report.boostAmount,
            boostShadowAmount: report.boostShadowAmount,
            localToneMapAmount: report.localToneMapAmount,
            localToneMapSupported: report.localToneMapSupported
        )
    }

    /// Decides whether a `CIRAWFilter` decode is scene-linear or fell back to Apple's
    /// display-referred SDR rendering. Neutrality requires `boostAmount`, `boostShadowAmount`
    /// and `localToneMapAmount` all confirmed at zero (`localToneMapSupported == false` means the
    /// readback was unavailable, so neutrality is not proven). Pure so the policy is testable on
    /// every platform.
    static func resolveDecodeTransfer(
        boostAmount: Float,
        boostShadowAmount: Float = 0,
        localToneMapAmount: Float,
        localToneMapSupported: Bool
    ) -> RawDecodeTransfer {
        let boostNeutral = boostAmount.isFinite && abs(boostAmount) <= 0.01
        let boostShadowNeutral = boostShadowAmount.isFinite && abs(boostShadowAmount) <= 0.01
        // localToneMapSupported == false means the local tone-map value could not be read back,
        // so its neutrality is not confirmed (never assume zero from an absent property).
        let localToneNeutral = localToneMapSupported
            && localToneMapAmount.isFinite
            && abs(localToneMapAmount) <= 0.01
        return boostNeutral && boostShadowNeutral && localToneNeutral
            ? .sceneLinear
            : .displayReferredInverseSRGB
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
        // Headroom gain only belongs to the verified scene-linear branch; a display-referred
        // fallback is never amplified (that would turn a lifted black pedestal into milky grey).
        let requestedScale = transfer == .sceneLinear ? linearScale : 1
        let scale = requestedScale.isFinite && requestedScale > 0 ? requestedScale : 1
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
