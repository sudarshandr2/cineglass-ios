import AVFoundation
import Foundation

/// Owns `AVCapturePhotoOutput` and bridges per-capture delegate callbacks into Swift concurrency.
///
/// Actor-isolated through `CameraActor`: every method is called from inside `CameraActor` only.
final class CapturePipeline {
    enum RawCaptureMode: String, Sendable, Equatable {
        case appleProRAW
        case bayerRAW
        case none
    }

    let photoOutput = AVCapturePhotoOutput()
    private(set) var rawMode: RawCaptureMode = .none
    private(set) var rawPixelFormatType: OSType = 0
    private(set) var isDepthEnabled = false
    private(set) var processedCodec: AVVideoCodecType = .jpeg
    /// Last rotation angle applied to the photo output connection (Portrait `90` by default).
    private(set) var videoRotationAngle: CGFloat = 90
    private var inFlightDelegates: [Int64: PhotoCaptureDelegate] = [:]

    var hasRawSupport: Bool { rawMode != .none }

    /// Adds the photo output and configures ProRAW / Bayer RAW, HEIF, and depth delivery.
    /// Runs inside the session's `beginConfiguration()` / `commitConfiguration()` block before
    /// `startRunning()`.
    func configure(with session: AVCaptureSession) throws {
        guard session.canAddOutput(photoOutput) else {
            throw CameraError.configurationFailed("The capture session rejected the photo output.")
        }
        session.addOutput(photoOutput)

        // Enable Apple ProRAW before the session starts running (avoids a lengthy reconfiguration).
        if photoOutput.isAppleProRAWSupported {
            photoOutput.isAppleProRAWEnabled = true
        }

        if let proRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isAppleProRAWPixelFormat($0) }) {
            rawMode = .appleProRAW
            rawPixelFormatType = proRAWFormat
        } else if let bayerFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }) {
            rawMode = .bayerRAW
            rawPixelFormatType = bayerFormat
        } else {
            rawMode = .none
            rawPixelFormatType = 0
        }

        processedCodec = photoOutput.availablePhotoCodecTypes.contains(.hevc) ? .hevc : .jpeg

        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
            isDepthEnabled = photoOutput.isDepthDataDeliveryEnabled
        } else {
            isDepthEnabled = false
        }

        updateVideoRotationAngle(videoRotationAngle)
    }

    // MARK: - Orientation

    /// Applies the interface rotation to the photo output connection so saved DNG / HEIF photos
    /// are always upright in Portrait, Landscape Left, and Landscape Right (EXIF + pixel rotation
    /// are handled by AVFoundation; no buffers are rotated on the preview stream).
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

    /// Builds fresh single-use photo settings for the next capture.
    ///
    /// - Parameters:
    ///   - rawEnabled: user preference from the viewfinder's `RAW` badge; when `false` (or when the
    ///     device has no RAW support) a processed HEIF/JPEG is captured alone.
    ///   - flashMode: hardware flash preference (`off` / `auto` / `on`), applied only when the
    ///     photo output explicitly supports it.
    func makeSettings(rawEnabled: Bool = true, flashMode: CameraFlashMode = .off) -> AVCapturePhotoSettings {
        let processedFormat: [String: Any] = [AVVideoCodecKey: processedCodec]
        let settings: AVCapturePhotoSettings
        if rawEnabled, rawMode != .none, rawPixelFormatType != 0 {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawPixelFormatType, processedFormat: processedFormat)
        } else {
            settings = AVCapturePhotoSettings(format: processedFormat)
        }
        if isDepthEnabled {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            settings.isDepthDataFiltered = true
        }
        let avFlashMode = Self.avFlashMode(for: flashMode)
        if photoOutput.supportedFlashModes.contains(avFlashMode) {
            settings.flashMode = avFlashMode
        }
        updateVideoRotationAngle(videoRotationAngle)
        return settings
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
