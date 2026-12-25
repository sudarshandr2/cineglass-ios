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

    /// Advertises the active format's clamped photo dimensions so 12 / 24 / 48MP ProRAW and HEIF
    /// captures are permitted. Call inside `session.beginConfiguration()` /
    /// `commitConfiguration()` after the device input + photo output are attached and the
    /// compatible format has been committed.
    ///
    /// * `isAppleProRAWSupported` is only checked here (never during `attach`).
    /// * `maxPhotoDimensions` must be an exact member of `device.activeFormat.supportedMaxPhotoDimensions`;
    ///   `CameraSessionPolicy.clampedPhotoDimensions` performs that clamping at the call site.
    func prepareForActiveFormat(maxPhotoDimensions: PhotoDimensions) {
        if photoOutput.isAppleProRAWSupported, !photoOutput.isAppleProRAWEnabled {
            photoOutput.isAppleProRAWEnabled = true
        }
        if maxPhotoDimensions.isValid {
            let width = Int32(clamping: maxPhotoDimensions.width)
            let height = Int32(clamping: maxPhotoDimensions.height)
            let current = photoOutput.maxPhotoDimensions
            if current.width != width || current.height != height {
                photoOutput.maxPhotoDimensions = CMVideoDimensions(width: width, height: height)
            }
        }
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

    /// Builds fresh single-use photo settings for the next capture across all four modes.
    ///
    /// * `.processZero`: 12-bit Bayer RAW (ProRAW only if Bayer is unavailable), `.speed`
    ///   prioritization, ≤ 12MP, no depth delivery.
    /// * `.nativeFilm`: Bayer RAW at 12MP, or Apple ProRAW at 24 / 48MP, `.balanced`, no depth
    ///   delivery on RAW captures.
    /// * `.appleProRAW`: Apple ProRAW Max at the selected resolution up to 48MP, `.quality`, no
    ///   depth delivery.
    /// * `.appleMaxProcessed`: 10-bit HEIF / JPEG at the selected resolution up to 48MP, `.quality`,
    ///   with native `AVDepthData` when the physical lens and format support it.
    func makeSettings(
        for request: CapturePipelineRequest,
        lens: PhysicalLensDescriptor
    ) -> AVCapturePhotoSettings {
        let mode = request.mode
        let supported = lens.photoResolutions
        let supportsBayer = capabilities.supportsBayerRAW
        let supportsProRAW = capabilities.supportsAppleProRAW

        let availableResolutions = mode.availableResolutions(
            supported: supported,
            supportsBayerRAW: supportsBayer,
            supportsAppleProRAW: supportsProRAW
        )
        let resolution: CaptureProcessingMode.Resolution? = {
            if let requested = request.resolution, availableResolutions.contains(requested) {
                return requested
            }
            let requested = request.resolution ?? .mp12
            return mode.fallbackResolution(
                for: requested,
                supported: supported,
                supportsBayerRAW: supportsBayer,
                supportsAppleProRAW: supportsProRAW
            ) ?? availableResolutions.first
        }()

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

        let processedFormat: [String: Any] = [AVVideoCodecKey: capabilities.processedCodec]
        var rawPixelFormat: OSType = 0
        switch rawKind {
        case .bayerRAW:
            rawPixelFormat = capabilities.bayerRawPixelFormatType
        case .appleProRAW:
            rawPixelFormat = capabilities.appleProRawPixelFormatType
        case .none:
            rawPixelFormat = 0
        }
        // Fall back to the other RAW flavour if the chosen one is unavailable.
        if rawKind != .none, rawPixelFormat == 0 {
            rawPixelFormat = supportsProRAW ? capabilities.appleProRawPixelFormatType : capabilities.bayerRawPixelFormatType
        }

        let settings: AVCapturePhotoSettings
        let didRequestRaw: Bool
        if rawKind != .none, rawPixelFormat != 0 {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawPixelFormat, processedFormat: processedFormat)
            didRequestRaw = true
        } else {
            settings = AVCapturePhotoSettings(format: processedFormat)
            didRequestRaw = false
        }

        // Resolution: request the frame matching the chosen class (12 / 24 / 48MP), clamped to the
        // active format's advertised maximum and only when the dimensions are actually supported.
        let targetDimensions: PhotoDimensions?
        if let resolution {
            targetDimensions = mode.targetDimensions(for: resolution, supported: supported)
                ?? supported.first(where: { $0.resolutionClass == resolution })
        } else {
            targetDimensions = nil
        }
        if let dims = targetDimensions {
            let clamped = clampedDimensions(dims, maximumWidth: capabilities.maxPhotoWidth, maximumHeight: capabilities.maxPhotoHeight)
            if clamped.isValid {
                let requested = CMVideoDimensions(width: Int32(clamping: clamped.width), height: Int32(clamping: clamped.height))
                if isDimensionSupported(requested, in: supported) {
                    settings.maxPhotoDimensions = requested
                }
            }
        }

        // Quality prioritization: never exceed the photo output's advertised maximum.
        // Stage 9B: pure Bayer RAW paths (Process Zero and 12MP Native Film) always request
        // `.speed` so AVFoundation returns a single-frame 14-bit Bayer DNG without multi-frame
        // Apple ISP fusion; 24/48MP ProRAW and Apple Max keep their calibrated priorities.
        let bypassFusion = mode == .processZero || (mode == .nativeFilm && resolution == .mp12)
        let requestedPriority: CaptureProcessingMode.QualityPriority = bypassFusion ? .speed : mode.qualityPriority
        settings.photoQualityPrioritization = Self.avQualityPriority(
            requestedPriority,
            maximum: photoOutput.maxPhotoQualityPrioritization
        )

        // Depth delivery: NEVER on a RAW capture (AVFoundation rejects simultaneous RAW + depth on
        // physical lenses); processed captures use native AVDepthData when the lens supports it.
        let wantsDepth = !didRequestRaw
            && capabilities.isDepthReady
            && request.lensSupportsDepthData
        settings.isDepthDataDeliveryEnabled = wantsDepth
        if wantsDepth {
            settings.embedsDepthDataInPhoto = true
            settings.isDepthDataFiltered = true
        }

        // Flash: only for processed, non-quality-prioritized captures without depth delivery.
        let avFlashMode = Self.avFlashMode(for: request.flashMode)
        if !didRequestRaw,
           !wantsDepth,
           settings.photoQualityPrioritization != .quality,
           photoOutput.supportedFlashModes.contains(avFlashMode) {
            settings.flashMode = avFlashMode
        }

        updateVideoRotationAngle(videoRotationAngle)
        return settings
    }

    private func clampedDimensions(_ dimensions: PhotoDimensions, maximumWidth: Int, maximumHeight: Int) -> PhotoDimensions {
        guard dimensions.isValid else { return dimensions }
        var width = dimensions.width
        var height = dimensions.height
        guard maximumWidth > 0, maximumHeight > 0 else { return dimensions }
        if width > maximumWidth || height > maximumHeight {
            // The requested frame exceeds what the photo output advertises: skip it so AVFoundation
            // keeps its own default instead of receiving an unsupported dimension.
            width = 0
            height = 0
        }
        return PhotoDimensions(width: width, height: height)
    }

    private func isDimensionSupported(_ dimension: CMVideoDimensions, in supported: [PhotoDimensions]) -> Bool {
        supported.contains(where: { $0.width == Int(dimension.width) && $0.height == Int(dimension.height) })
    }

    private static func avQualityPriority(
        _ priority: CaptureProcessingMode.QualityPriority,
        maximum: AVCapturePhotoOutput.QualityPrioritization
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        let requested: AVCapturePhotoOutput.QualityPrioritization
        switch priority {
        case .speed: requested = .speed
        case .balanced: requested = .balanced
        case .quality: requested = .quality
        }
        return requested.rawValue <= maximum.rawValue ? requested : maximum
    }

    private static func avFlashMode(for mode: CameraFlashMode) -> AVCaptureDevice.FlashMode {
        switch mode {
        case .off: .off
        case .auto: .auto
        case .on: .on
        }
    }

    /// Starts a capture and retains its one-shot delegate until the continuation resumes.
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
