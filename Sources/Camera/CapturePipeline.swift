import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Per-capture request handed to `CapturePipeline.makeSettings(...)`.
struct CapturePipelineRequest: Sendable, Equatable {
    let mode: CaptureProcessingMode
    /// Requested resolution class (already resolved against the active physical lens when possible).
    let resolution: CaptureProcessingMode.Resolution?
    let flashMode: CameraFlashMode
    /// `true` when the active physical lens supports AVDepthData on the current format.
    let lensSupportsDepthData: Bool
    /// `true` when the active physical lens is the 24 mm-class Main sensor.
    let isMainSensor: Bool
    let nativeFocalLength35mm: Double
    /// Centered digital focal crop `max(1, targetFocal / physicalBase)` applied to the capture.
    let cropZoomFactor: Double
    /// `false` when the user explicitly picked a resolution class (auto-48MP is then skipped).
    let allowsAuto48MPReadout: Bool

    init(
        mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution?,
        flashMode: CameraFlashMode,
        lensSupportsDepthData: Bool,
        isMainSensor: Bool = false,
        nativeFocalLength35mm: Double = 24.0,
        cropZoomFactor: Double = 1.0,
        allowsAuto48MPReadout: Bool = true
    ) {
        self.mode = mode
        self.resolution = resolution
        self.flashMode = flashMode
        self.lensSupportsDepthData = lensSupportsDepthData
        self.isMainSensor = isMainSensor
        self.nativeFocalLength35mm = nativeFocalLength35mm
        self.cropZoomFactor = cropZoomFactor
        self.allowsAuto48MPReadout = allowsAuto48MPReadout
    }
}

/// Snapshot of `AVCapturePhotoOutput` capabilities for the active physical lens + session format.
struct CaptureOutputCapabilities: Sendable, Equatable {
    /// Bayer RAW pixel format offered for the current input/format (`0` when unavailable).
    let bayerRawPixelFormatType: OSType
    /// Apple ProRAW pixel format offered for the current input/format (`0` when unavailable).
    let appleProRawPixelFormatType: OSType
    let isAppleProRAWEnabled: Bool
    /// `photoOutput.isDepthDataDeliverySupported` for the active physical device + format.
    let isDepthDataDeliverySupported: Bool
    /// `photoOutput.isDepthDataDeliveryEnabled` (output-level depth delivery flag).
    let isOutputDepthDeliveryEnabled: Bool
    /// HEVC when available (10-bit HEIF), otherwise JPEG.
    let processedCodec: AVVideoCodecType
    /// `photoOutput.maxPhotoDimensions` currently advertised.
    let maxPhotoWidth: Int
    let maxPhotoHeight: Int

    static let none = CaptureOutputCapabilities(
        bayerRawPixelFormatType: 0,
        appleProRawPixelFormatType: 0,
        isAppleProRAWEnabled: false,
        isDepthDataDeliverySupported: false,
        isOutputDepthDeliveryEnabled: false,
        processedCodec: .jpeg,
        maxPhotoWidth: 0,
        maxPhotoHeight: 0
    )

    var supportsBayerRAW: Bool { bayerRawPixelFormatType != 0 }
    var supportsAppleProRAW: Bool { appleProRawPixelFormatType != 0 && isAppleProRAWEnabled }
    /// `true` when depth data can actually be requested on a processed capture.
    var isDepthReady: Bool { isDepthDataDeliverySupported && isOutputDepthDeliveryEnabled }
}

/// Live `AVCaptureSession` / active-format snapshot captured on `CameraSessionQueue`
/// immediately before building photo settings, so `makeSettings` validates every field against
/// the real state instead of stale values cached at configuration time.
struct CaptureOutputContext: Sendable, Equatable {
    let isSessionRunning: Bool
    let isVideoConnectionActive: Bool
    /// Exact `device.activeFormat.supportedMaxPhotoDimensions` members.
    let activeFormatMaxPhotoDimensions: [PhotoDimensions]
    let videoZoomFactor: Double
}

/// Owns `AVCapturePhotoOutput` and bridges per-capture delegate callbacks into Swift concurrency.
///
/// Actor-isolated through `CameraActor`: every method is called from inside `CameraActor` only.
///
/// Stage 9A:
/// * Supports all four capture modes (`.processZero`, `.nativeFilm`, `.appleProRAW`,
///   `.appleMaxProcessed`) with dynamic `maxPhotoDimensions` (12 / 24 / 48MP) and per-mode
///   `photoQualityPrioritization`.
/// * Never enables `isDepthDataDeliveryEnabled` on a RAW capture settings object — RAW + depth is
///   rejected by AVFoundation on physical lenses, so RAW modes rely on Depth Pro 2 for depth while
///   processed captures keep native `AVDepthData` when the active lens supports it.
/// * Queries `photoOutput.isDepthDataDeliverySupported` / RAW pixel formats for the active physical
///   device + format after every session reconfiguration.
final class CapturePipeline {
    let photoOutput = AVCapturePhotoOutput()
    private(set) var capabilities: CaptureOutputCapabilities = .none
    /// Last rotation angle applied to the photo output connection (Portrait `90` by default).
    private(set) var videoRotationAngle: CGFloat = 90
    private var inFlightDelegates: [Int64: PhotoCaptureDelegate] = [:]
    private var didAttachOutput = false

    /// 14-bit pure Bayer CFA formats in preference order (RGGB, BGGR, GRBG, GBRG).
    private static let preferred14BitBayerFormats: [OSType] = [
        kCVPixelFormatType_14Bayer_RGGB,
        kCVPixelFormatType_14Bayer_BGGR,
        kCVPixelFormatType_14Bayer_GRBG,
        kCVPixelFormatType_14Bayer_GBRG
    ]

    /// Best pure Bayer RAW pixel format among the formats advertised by `AVCapturePhotoOutput`.
    ///
    /// Prefers 14-bit RGGB/BGGR/GRBG/GBRG, then any other 14-bit Bayer, then 12-bit Bayer. Every
    /// candidate is validated with `AVCapturePhotoOutput.isBayerRAWPixelFormat(_:)`, so Apple
    /// ProRAW formats can never be selected here.
    private static func preferredBayerPixelFormat(from availableRawFormats: [OSType]) -> OSType? {
        let bayerFormats = availableRawFormats.filter { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        guard !bayerFormats.isEmpty else { return nil }
        if let preferred = preferred14BitBayerFormats.first(where: { bayerFormats.contains($0) }) {
            return preferred
        }
        return bayerFormats.first
    }

    var hasRawSupport: Bool { capabilities.supportsBayerRAW || capabilities.supportsAppleProRAW }
    var isDepthEnabled: Bool { capabilities.isDepthReady }

    // MARK: - Session wiring

    /// Adds the photo output. Must run inside the session's `beginConfiguration()` /
    /// `commitConfiguration()` block before `startRunning()`.
    ///
    /// Stage 9A.1: **never** reads/enables `isAppleProRAWSupported` / `isAppleProRAWEnabled` here.
    /// ProRAW is only enabled in `prepareForActiveFormat(maxPhotoDimensions:)`, after the device
    /// input + photo output are attached and a compatible format has been committed.
    func attach(to session: AVCaptureSession) throws {
        guard !didAttachOutput else { return }
        guard session.canAddOutput(photoOutput) else {
            throw CameraError.configurationFailed("The capture session rejected the photo output.")
        }
        session.addOutput(photoOutput)
        if photoOutput.maxPhotoQualityPrioritization != .quality {
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        didAttachOutput = true
        updateVideoRotationAngle(videoRotationAngle)
    }

    /// `true` when the photo output currently allows depth data delivery (output-level flag).
    var isOutputDepthDeliveryEnabled: Bool { photoOutput.isDepthDataDeliveryEnabled }

    /// Sets `photoOutput.maxPhotoDimensions` to an exact member of `activeFormatSupported`.
    /// Never writes a synthesized or out-of-range dimension (the setter throws on non-members).
    @discardableResult
    func syncMaxPhotoDimensions(
        _ requested: PhotoDimensions?,
        activeFormatSupported: [PhotoDimensions]
    ) -> CMVideoDimensions? {
        guard let chosen = CameraSessionPolicy.clampedPhotoDimensions(requested, supported: activeFormatSupported),
              chosen.isValid else {
            return nil
        }
        let target = CMVideoDimensions(width: Int32(clamping: chosen.width), height: Int32(clamping: chosen.height))
        let current = photoOutput.maxPhotoDimensions
        if current.width != target.width || current.height != target.height {
            photoOutput.maxPhotoDimensions = target
        }
        return target
    }

    /// Advertises the active format's clamped photo dimensions so 12 / 24 / 48MP ProRAW and HEIF
    /// captures are permitted. Call inside `session.beginConfiguration()` /
    /// `commitConfiguration()` after the device input + photo output are attached and the
    /// compatible format has been committed.
    ///
    /// * `isAppleProRAWSupported` is only checked here (never during `attach`).
    /// * `maxPhotoDimensions` is synchronized strictly to an exact member of `activeFormatSupported`.
    func prepareForActiveFormat(
        maxPhotoDimensions: PhotoDimensions,
        activeFormatSupported: [PhotoDimensions]
    ) {
        if photoOutput.isAppleProRAWSupported, !photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = true
        }
        _ = syncMaxPhotoDimensions(maxPhotoDimensions, activeFormatSupported: activeFormatSupported)
    }

    /// Rolls the photo output back to minimal safe flags inside the fallback configuration block
    /// (`.photo` preset + built-in wide camera, no ProRAW / depth delivery).
    func prepareForSafeFallback() {
        if photoOutput.isAppleProRAWSupported, photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = false
        }
        if photoOutput.isDepthDataDeliveryEnabled {
            photoOutput.isDepthDataDeliveryEnabled = false
        }
    }

    /// `true` when the current physical input + format can deliver Apple ProRAW once enabled.
    var isAppleProRAWSupportedByOutput: Bool { photoOutput.isAppleProRAWSupported }

    /// Enables or disables Apple ProRAW capture (call inside `session.beginConfiguration()` /
    /// `commitConfiguration()`). Disabling exposes Bayer RAW pixel formats for Process Zero /
    /// 12MP Native Film on devices that only list Bayer RAW while ProRAW is off; enabling exposes
    /// the Apple ProRAW format for 24 / 48MP Native Film and ProRAW Max.
    @discardableResult
    func setAppleProRAWEnabled(_ enabled: Bool) -> Bool {
        guard photoOutput.isAppleProRAWSupported else { return false }
        if photoOutput.isAppleProRAWEnabled != enabled {
            photoOutput.isAppleProRAWEnabled = enabled
        }
        return photoOutput.isAppleProRAWEnabled
    }

    /// Enables or disables output-level depth delivery. Call inside
    /// `session.beginConfiguration()` / `commitConfiguration()`. Enabling is only requested when
    /// `photoOutput.isDepthDataDeliverySupported` is `true` for the active physical lens + format.
    func setOutputDepthDeliveryEnabled(_ enabled: Bool) {
        let supported = enabled && photoOutput.isDepthDataDeliverySupported
        if photoOutput.isDepthDataDeliveryEnabled != supported {
            photoOutput.isDepthDataDeliveryEnabled = supported
        }
    }

    /// Re-reads RAW formats, depth support, codec, and max photo dimensions for the current device
    /// input and active format. Call after the session commits an input / format / depth change.
    @discardableResult
    func refreshCapabilities() -> CaptureOutputCapabilities {
        let rawFormats = photoOutput.availableRawPhotoPixelFormatTypes
        let proRAW = rawFormats.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) ?? 0
        // Stage 9B: prefer true single-frame 14-bit Bayer CFA RAW (RGGB/BGGR/GRBG/GBRG) so
        // Process Zero and 12MP Native Film bypass Apple ISP fusion entirely.
        let bayer = Self.preferredBayerPixelFormat(from: rawFormats) ?? 0
        let codec: AVVideoCodecType = photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg
        let maxDims = photoOutput.maxPhotoDimensions
        capabilities = CaptureOutputCapabilities(
            bayerRawPixelFormatType: bayer,
            appleProRawPixelFormatType: proRAW,
            isAppleProRAWEnabled: photoOutput.isAppleProRAWEnabled && photoOutput.isAppleProRAWSupported,
            isDepthDataDeliverySupported: photoOutput.isDepthDataDeliverySupported,
            isOutputDepthDeliveryEnabled: photoOutput.isDepthDataDeliveryEnabled,
            processedCodec: codec,
            maxPhotoWidth: Int(maxDims.width),
            maxPhotoHeight: Int(maxDims.height)
        )
        return capabilities
    }

    // MARK: - Orientation

    /// Applies the interface rotation to the photo output connection so saved DNG / HEIF photos
    /// are always upright in Portrait, Landscape Left, and Landscape Right.
    @discardableResult
    func updateVideoRotationAngle(_ angle: CGFloat) -> CGFloat {
        let normalized = CameraVideoRotation.normalizedAngle(angle)
        videoRotationAngle = normalized
        guard let connection = photoOutput.connection(with: .video) else { return normalized }
        guard connection.isVideoRotationAngleSupported(normalized) else { return normalized }
        if connection.videoRotationAngle != normalized {
            connection.videoRotationAngle = normalized
        }
        return normalized
    }

    // MARK: - Settings

    /// Builds fresh single-use photo settings validated against the live `AVCapturePhotoOutput`
    /// state and active format, throwing a typed error instead of ever passing an incompatible
    /// request into the uncatchable `capturePhoto(with:delegate:)` exception boundary.
    ///
    /// * `.processZero`: Bayer RAW (`photoQualityPrioritization == .speed`, zoom `1.0`), ProRAW
    ///   fallback when the lens only exposes ProRAW, or processed HEIF/JPEG if raw is invalid.
    /// * `.nativeFilm`: Bayer RAW at 12MP when zoom is `1.0`, Apple ProRAW at 24/48MP, `.balanced`.
    /// * `.appleProRAW`: Apple ProRAW at up to 48MP, `.quality`, no depth delivery.
    /// * `.appleMaxProcessed`: 10-bit HEIF / JPEG at up to 48MP, native `AVDepthData` when ready.
    func makeSettings(
        for request: CapturePipelineRequest,
        lens: PhysicalLensDescriptor,
        context: CaptureOutputContext
    ) throws -> AVCapturePhotoSettings {
        guard context.isSessionRunning else {
            throw CameraError.captureFailed("The capture session is not running.")
        }
        guard context.isVideoConnectionActive else {
            throw CameraError.captureFailed("The photo output video connection is inactive.")
        }
        let liveRawFormats = photoOutput.availableRawPhotoPixelFormatTypes
        guard let processedCodec = Self.preferredProcessedCodec(from: photoOutput.availablePhotoCodecTypes) else {
            throw CameraError.captureFailed("The photo output advertises no usable processed photo codec.")
        }
        // Refresh RAW / depth / codec capabilities from the live photo output right before capture.
        let caps = refreshCapabilities()
        let mode = request.mode
        let supported = context.activeFormatMaxPhotoDimensions.isEmpty
            ? lens.photoResolutions
            : context.activeFormatMaxPhotoDimensions
        let supportsBayer = caps.supportsBayerRAW
        let supportsProRAW = caps.supportsAppleProRAW

        // Resolution: live auto-48MP optical-crop readout on the 24 mm Main sensor when cropped
        // (> 1.15×), respecting explicit user overrides and falling back cleanly when the active
        // format does not advertise a 48 MP class (low-light / non-48MP format, Process Zero).
        let resolution: CaptureProcessingMode.Resolution? = Auto48MPReadoutPolicy.resolvedResolution(
            mode: mode,
            requested: request.resolution,
            supported: supported,
            supportsBayerRAW: supportsBayer,
            supportsAppleProRAW: supportsProRAW,
            isMainSensor: request.isMainSensor,
            nativeFocalLength35mm: request.nativeFocalLength35mm,
            cropZoomFactor: request.cropZoomFactor,
            userSelectedResolutionExplicitly: !request.allowsAuto48MPReadout
        )

        let rawKind: CaptureProcessingMode.RawKind
        if let resolution {
            rawKind = mode.rawKind(
                for: resolution,
                supportsBayerRAW: supportsBayer,
                supportsAppleProRAW: supportsProRAW
            )
        } else {
            rawKind = .none
        }

        // RAW validation: live membership + Bayer zoom / ProRAW-enabled consistency. Any failure
        // falls back cleanly to processed HEIF/JPEG instead of crashing AVFoundation.
        var rawPixelFormat: OSType = 0
        if rawKind != .none {
            let preferred: [OSType] = rawKind == .bayerRAW
                ? [caps.bayerRawPixelFormatType, caps.appleProRawPixelFormatType]
                : [caps.appleProRawPixelFormatType, caps.bayerRawPixelFormatType]
            for candidate in preferred where candidate != 0 {
                if let valid = validatedRawPixelFormat(
                    candidate,
                    liveRawFormats: liveRawFormats,
                    zoomFactor: context.videoZoomFactor
                ) {
                    rawPixelFormat = valid
                    break
                }
            }
        }
        let isBayerSelected = rawPixelFormat != 0 && AVCapturePhotoOutput.isBayerRAWPixelFormat(rawPixelFormat)
        let bypassFusion = isBayerSelected || mode == .processZero || (mode == .nativeFilm && resolution == .mp12)
        let requestedPriority: CaptureProcessingMode.QualityPriority = bypassFusion ? .speed : mode.qualityPriority

        let processedFormat: [String: Any] = [AVVideoCodecKey: processedCodec]
        let settings: AVCapturePhotoSettings
        if rawPixelFormat != 0 {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawPixelFormat, processedFormat: processedFormat)
        } else {
            settings = AVCapturePhotoSettings(format: processedFormat)
        }

        // Quality prioritization never exceeds the photo output's advertised maximum.
        settings.photoQualityPrioritization = Self.clampedQualityPriority(
            requestedPriority,
            maximum: photoOutput.maxPhotoQualityPrioritization
        )

        // Resolution: an exact member of BOTH the active format's supportedMaxPhotoDimensions and
        // <= photoOutput.maxPhotoDimensions; otherwise leave AVFoundation's default untouched.
        let outputMax = photoOutput.maxPhotoDimensions
        if outputMax.width > 0, outputMax.height > 0 {
            let activeSupported = CameraSessionPolicy.supportedPhotoDimensions(
                from: context.activeFormatMaxPhotoDimensions
            )
            let maxWidth = Int(outputMax.width)
            let maxHeight = Int(outputMax.height)
            let allowed = activeSupported.filter {
                $0.width <= maxWidth && $0.height <= maxHeight
            }
            if let resolution,
               let target = mode.targetDimensions(for: resolution, supported: allowed),
               activeSupported.contains(where: { $0.width == target.width && $0.height == target.height }),
               allowed.contains(where: { $0.width == target.width && $0.height == target.height }) {
                settings.maxPhotoDimensions = CMVideoDimensions(
                    width: Int32(clamping: target.width),
                    height: Int32(clamping: target.height)
                )
            }
        }

        // Depth delivery: NEVER on a RAW capture; processed captures use native AVDepthData when
        // the lens + output pipeline are actually ready for it.
        let wantsDepth = rawPixelFormat == 0
            && caps.isDepthReady
            && request.lensSupportsDepthData
        if wantsDepth {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            settings.isDepthDataFiltered = true
        }

        // Flash: only when the requested mode is supported; RAW and depth captures force `.off`.
        let requestedFlash = Self.avFlashMode(for: request.flashMode)
        let desiredFlash: AVCaptureDevice.FlashMode = (rawPixelFormat == 0 && !wantsDepth)
            ? requestedFlash
            : .off
        let resolvedFlash = photoOutput.supportedFlashModes.contains(desiredFlash) ? desiredFlash : .off
        if photoOutput.supportedFlashModes.contains(resolvedFlash) {
            settings.flashMode = resolvedFlash
        }

        updateVideoRotationAngle(videoRotationAngle)
        return settings
    }

    /// Preferred compressed codec from the photo output's live `availablePhotoCodecTypes`.
    private static func preferredProcessedCodec(from available: [AVVideoCodecType]) -> AVVideoCodecType? {
        if available.contains(.hevc) { return .hevc }
        if available.contains(.jpeg) { return .jpeg }
        return available.first
    }

    /// Validates one RAW pixel format against live availability and the documented capture rules.
    private func validatedRawPixelFormat(
        _ format: OSType,
        liveRawFormats: [OSType],
        zoomFactor: Double
    ) -> OSType? {
        guard format != 0, liveRawFormats.contains(format) else { return nil }
        if AVCapturePhotoOutput.isBayerRAWPixelFormat(format) {
            // Bayer RAW requires `.speed` prioritization and strictly 1.0x hardware zoom.
            guard zoomFactor.isFinite, abs(zoomFactor - 1.0) <= 1e-3 else { return nil }
            return format
        }
        if AVCapturePhotoOutput.isAppleProRAWPixelFormat(format) {
            guard photoOutput.isAppleProRAWSupported, photoOutput.isAppleProRAWEnabled else { return nil }
            return format
        }
        return nil
    }

    private static func clampedQualityPriority(
        _ priority: CaptureProcessingMode.QualityPriority,
        maximum: AVCapturePhotoOutput.QualityPrioritization
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        let requested: AVCapturePhotoOutput.QualityPrioritization
        switch priority {
        case .speed: requested = .speed
        case .balanced: requested = .balanced
        case .quality: requested = .quality
        }
        let order: [AVCapturePhotoOutput.QualityPrioritization] = [.speed, .balanced, .quality]
        let requestedIndex = order.firstIndex(of: requested) ?? 1
        let maximumIndex = order.firstIndex(of: maximum) ?? (order.count - 1)
        return order[min(requestedIndex, maximumIndex)]
    }

    private static func avFlashMode(for mode: CameraFlashMode) -> AVCaptureDevice.FlashMode {
        switch mode {
        case .off: .off
        case .auto: .auto
        case .on: .on
        }
    }

    /// Starts a capture and retains its one-shot delegate until `CameraActor` releases it.
    func startCapture(
        settings: AVCapturePhotoSettings,
        metadata: CaptureMetadata,
        continuation: CheckedContinuation<CapturedFramePayload, any Error>
    ) {
        let delegate = PhotoCaptureDelegate(continuation: continuation, metadata: metadata)
        inFlightDelegates[settings.uniqueID] = delegate
        photoOutput.capturePhoto(with: settings, delegate: delegate)
    }

    /// Releases the delegate once `CameraActor` has resumed from the capture continuation.
    func releaseDelegate(for captureID: Int64) {
        inFlightDelegates[captureID] = nil
    }
}
