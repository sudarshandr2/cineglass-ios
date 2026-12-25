import AVFoundation
import CoreVideo
import Foundation

/// One-shot photo capture delegate that extracts `Sendable` data inside the AVFoundation
/// callback queue and resumes a `CheckedContinuation` exactly once.
///
/// No non-`Sendable` `AVCapturePhoto` / `AVDepthData` value ever crosses an isolation boundary:
/// only `Data`, integers, and `CaptureMetadata` leave the delegate callbacks.
final class PhotoCaptureDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let continuation: CheckedContinuation<CapturedFramePayload, any Error>
    private let metadata: CaptureMetadata
    private let lock = NSLock()

    private var rawDNGData: Data?
    private var processedData: Data?
    private var depthMapData: Data?
    private var pixelWidth = 0
    private var pixelHeight = 0
    private var processingError: (any Error)?
    private var isResumed = false

    init(continuation: CheckedContinuation<CapturedFramePayload, any Error>, metadata: CaptureMetadata) {
        self.continuation = continuation
        self.metadata = metadata
    }

    // MARK: - AVCapturePhotoCaptureDelegate

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: (any Error)?
    ) {
        if let error {
            lock.lock()
            if processingError == nil { processingError = error }
            lock.unlock()
            return
        }

        let data = photo.fileDataRepresentation()
        let isRaw = photo.isRawPhoto
        let processedDimensions = photo.resolvedSettings.photoDimensions
        let rawDimensions = photo.resolvedSettings.rawPhotoDimensions
        let depthArchive = photo.depthData.flatMap { Self.serializeDepthData($0) }

        lock.lock()
        if isRaw {
            if rawDNGData == nil { rawDNGData = data }
            // RAW dimensions are authoritative (they describe the full-resolution DNG even when
            // the companion processed HEIF arrives first or at a different size).
            if rawDimensions.width > 0, rawDimensions.height > 0 {
                pixelWidth = Int(rawDimensions.width)
                pixelHeight = Int(rawDimensions.height)
            } else if pixelWidth == 0 {
                pixelWidth = Int(processedDimensions.width)
                pixelHeight = Int(processedDimensions.height)
            }
        } else {
            if processedData == nil { processedData = data }
            if pixelWidth == 0, processedDimensions.width > 0, processedDimensions.height > 0 {
                pixelWidth = Int(processedDimensions.width)
                pixelHeight = Int(processedDimensions.height)
            }
        }
        if let depthArchive, depthMapData == nil {
            depthMapData = depthArchive
        }
        lock.unlock()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: (any Error)?
    ) {
        lock.lock()
        guard !isResumed else {
            lock.unlock()
            return
        }
        isResumed = true
        let raw = rawDNGData
        let processed = processedData
        let depth = depthMapData
        let storedError = processingError
        var width = pixelWidth
        var height = pixelHeight
        lock.unlock()

        if width == 0 || height == 0 {
            let fallback = resolvedSettings.photoDimensions
            width = Int(fallback.width)
            height = Int(fallback.height)
        }

        if let error {
            continuation.resume(throwing: CameraError.captureFailed(error.localizedDescription))
            return
        }
        if let storedError {
            continuation.resume(throwing: CameraError.captureFailed(storedError.localizedDescription))
            return
        }
        guard raw != nil || processed != nil else {
            continuation.resume(throwing: CameraError.captureFailed("The photo output returned no image data."))
            return
        }

        let payload = CapturedFramePayload(
            rawDNGData: raw,
            heifData: processed,
            depthMapData: depth,
            metadata: metadata,
            pixelWidth: width,
            pixelHeight: height
        )
        continuation.resume(returning: payload)
    }

    // MARK: - Depth serialization

    /// Converts the native `AVDepthData` pixel buffer into a binary-plist `DepthMapArchive`.
    static func serializeDepthData(_ depthData: AVDepthData) -> Data? {
        let buffer = depthData.depthDataMap
        let pixelFormat = CVPixelBufferGetPixelFormatType(buffer)
        let isDisparity: Bool
        let isFloat16: Bool
        switch pixelFormat {
        case kCVPixelFormatType_DepthFloat32:
            isDisparity = false
            isFloat16 = false
        case kCVPixelFormatType_DepthFloat16:
            isDisparity = false
            isFloat16 = true
        case kCVPixelFormatType_DisparityFloat32:
            isDisparity = true
            isFloat16 = false
        case kCVPixelFormatType_DisparityFloat16:
            isDisparity = true
            isFloat16 = true
        default:
            return nil
        }

        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else { return nil }

        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return nil }

        var values = [Float](repeating: 0, count: width * height)
        values.withUnsafeMutableBufferPointer { destination in
            guard let destinationBase = destination.baseAddress else { return }
            for row in 0..<height {
                let rowPointer = UnsafeRawPointer(baseAddress).advanced(by: row * rowBytes)
                if isFloat16 {
                    let source = rowPointer.assumingMemoryBound(to: UInt16.self)
                    for column in 0..<width {
                        destinationBase[row * width + column] = Self.float32(fromFloat16Bits: source[column])
                    }
                } else {
                    let source = rowPointer.assumingMemoryBound(to: Float.self)
                    (destinationBase + row * width).update(from: source, count: width)
                }
            }
        }

        let archive = DepthMapArchive(
            width: width,
            height: height,
            isDisparity: isDisparity,
            depthDataAccuracyRawValue: depthData.depthDataAccuracy.rawValue,
            isFiltered: depthData.isDepthDataFiltered,
            values: values
        )
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(archive)
    }

    /// Converts IEEE-754 binary16 bits to `Float` without relying on platform `Float16` availability.
    static func float32(fromFloat16Bits bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        var exponent = UInt32((bits >> 10) & 0x1F)
        var mantissa = UInt32(bits & 0x03FF)
        if exponent == 0 {
            if mantissa == 0 {
                return Float(bitPattern: sign)
            }
            exponent = 127 - 15 + 1
            while (mantissa & 0x0400) == 0 {
                mantissa <<= 1
                exponent -= 1
            }
            mantissa &= 0x03FF
            return Float(bitPattern: sign | (exponent << 23) | (mantissa << 13))
        } else if exponent == 31 {
            return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13))
        }
        return Float(bitPattern: sign | ((exponent + 112) << 23) | (mantissa << 13))
    }
}
