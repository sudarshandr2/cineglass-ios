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
    }

    /// Builds fresh single-use photo settings for the next capture.
    func makeSettings() -> AVCapturePhotoSettings {
        let processedFormat: [String: Any] = [AVVideoCodecKey: processedCodec]
        let settings: AVCapturePhotoSettings
        if rawMode != .none, rawPixelFormatType != 0 {
            settings = AVCapturePhotoSettings(rawPixelFormatType: rawPixelFormatType, processedFormat: processedFormat)
        } else {
            settings = AVCapturePhotoSettings(format: processedFormat)
        }
        if isDepthEnabled {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            settings.isDepthDataFiltered = true
        }
        return settings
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
