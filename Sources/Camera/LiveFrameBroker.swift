import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Metal
import QuartzCore

/// One zero-copy live video frame wrapped into Metal textures.
///
/// `yTexture` is the full-range `r8Unorm` luma plane (`Y'`), `cbcrTexture` the interleaved
/// `rg8Unorm` chroma plane (`Cb`, `Cr`) of a 420 bi-planar full-range pixel buffer. The
/// underlying `CVMetalTexture` wrappers are retained so both textures stay valid while displayed.
struct LiveFrameTextures: @unchecked Sendable {
    let yImage: CVMetalTexture
    let cbcrImage: CVMetalTexture
    let yTexture: MTLTexture
    let cbcrTexture: MTLTexture
    /// `true` when the pixel buffer is full-range Y'CbCr (0–255); `false` for video-range
    /// (Y' 16–235 / CbCr 16–240). The live shader must decode with the buffer's real range —
    /// treating a video-range frame as full-range lifts blacks (~6 % grey) and clips whites.
    let isFullRange: Bool
    /// Luma plane dimensions (landscape sensor orientation).
    let width: Int
    let height: Int
    let timestamp: TimeInterval
    let frameIndex: UInt64
}

/// Stage 9B unified live frame broker.
///
/// A **single** `AVCaptureVideoDataOutput` (`kCVPixelFormatType_420YpCbCr8BiPlanarFullRange`)
/// attached to the running photo session feeds:
/// 1. **60 fps zero-copy Metal live preview** — each sample buffer's Y and CbCr planes are wrapped
///    through one `CVMetalTextureCache` into `r8Unorm` / `rg8Unorm` GPU textures (no CPU pixel
///    copies) and yielded on `frames()` (buffering-newest-1).
/// 2. **Throttled ~6 fps 64-bin luminance histogram** — the same callback reads a 64×48 strided
///    sample of the Y plane at most `LiveHistogramMath.maximumFramesPerSecond` times per second and
///    yields normalized bins on `histogramStream()`.
///
/// Adding this output never modifies `AVCapturePhotoOutput` (`isHighestPhotoQualitySupported`
/// 48MP, ProRAW and Bayer RAW stills are untouched).
final class LiveFrameBroker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let output = AVCaptureVideoDataOutput()

    /// Serial callback queue required by `AVCaptureVideoDataOutput.setSampleBufferDelegate`.
    /// Documented GCD exception alongside `CameraSessionQueue` and `DepthPro2WorkerQueue`.
    private let sampleQueue = DispatchQueue(label: "com.cineglass.live-frame-broker", qos: .userInitiated)
    private let stateLock = NSLock()
    private var frameContinuation: AsyncStream<LiveFrameTextures>.Continuation?
    private var histogramContinuation: AsyncStream<[Float]>.Continuation?
    private var latestFrame: LiveFrameTextures?
    private var latestHistogram: [Float]?
    private var frameIndex: UInt64 = 0
    private var lastHistogramSampleTime: TimeInterval = 0
    private var isAttached = false

    private var metalDevice: MTLDevice?
    private var textureCache: CVMetalTextureCache?

    // MARK: - Session wiring (CameraActor / CameraSessionQueue only)

    /// Attaches the video data output. Must be called inside `session.beginConfiguration()` /
    /// `commitConfiguration()` on `CameraSessionQueue`.
    func configure(with session: AVCaptureSession, device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        stateLock.lock()
        let alreadyAttached = isAttached
        if let device, textureCache == nil {
            metalDevice = device
            var cache: CVMetalTextureCache?
            let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
            if status == kCVReturnSuccess {
                textureCache = cache
            }
        }
        stateLock.unlock()
        guard !alreadyAttached, session.canAddOutput(output) else { return }

        output.alwaysDiscardsLateVideoFrames = true
        // Stage 9C: the live preview output is launch-critical and must stay non-deferred so
        // Metal viewfinder frames begin immediately while the photo output initializes later.
        if #available(iOS 26.0, *) {
            if output.isDeferredStartSupported {
                output.isDeferredStartEnabled = false
            }
        }
        let preferredFormats: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        if let format = preferredFormats.first(where: { output.availableVideoPixelFormatTypes.contains($0) }) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(format)]
        }
        session.addOutput(output)
        // Orientation is applied exactly once, manually, in LiveViewfinder.metal around UV center
        // (0.5, 0.5). Keep the video-data connection unrotated so raw sensor frames stay strictly
        // landscape; this prevents double-rotation / off-center drift on device orientation change.
        if let connection = output.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = false
            }
        }
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        stateLock.lock()
        isAttached = true
        stateLock.unlock()
    }

    /// Landscape-normalized aspect ratio (`width >= height`) of the most recent live frame, so
    /// tap-to-focus uses the exact same sensorAspect as the live shader.
    var latestFrameLandscapeAspectRatio: Double? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let frame = latestFrame else { return nil }
        let w = max(frame.width, 1)
        let h = max(frame.height, 1)
        return Double(max(w, h)) / Double(min(w, h))
    }

    /// Detaches the video data output while rolling back to the safe `.photo` session.
    func detach(from session: AVCaptureSession) {
        if session.outputs.contains(output) {
            session.removeOutput(output)
        }
        output.setSampleBufferDelegate(nil, queue: nil)
        stateLock.lock()
        isAttached = false
        stateLock.unlock()
    }

    /// `true` when the video data output is attached to a session.
    var attached: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isAttached
    }

    /// Finishes open preview / histogram streams while keeping the output attached, so background
    /// stop + foreground restart can reuse the configured session without mutating it.
    func finishStreams() {
        stateLock.lock()
        let openFrame = frameContinuation
        let openHistogram = histogramContinuation
        frameContinuation = nil
        histogramContinuation = nil
        stateLock.unlock()
        openFrame?.finish()
        openHistogram?.finish()
    }

    // MARK: - Streams

    /// 60 fps live frame stream, seeded with the most recent frame when available.
    func frames() -> AsyncStream<LiveFrameTextures> {
        let (stream, newContinuation) = AsyncStream<LiveFrameTextures>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateLock.lock()
        let previous = frameContinuation
        frameContinuation = newContinuation
        let seed = latestFrame
        stateLock.unlock()
        previous?.finish()
        if let seed {
            newContinuation.yield(seed)
        }
        newContinuation.onTermination = { [weak self] _ in
            self?.clearFrameContinuation()
        }
        return stream
    }

    /// ~6 fps histogram stream, seeded with the most recent 64-bin histogram when available.
    func histogramStream() -> AsyncStream<[Float]> {
        let (stream, newContinuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateLock.lock()
        let previous = histogramContinuation
        histogramContinuation = newContinuation
        let seed = latestHistogram
        stateLock.unlock()
        previous?.finish()
        if let seed {
            newContinuation.yield(seed)
        }
        newContinuation.onTermination = { [weak self] _ in
            self?.clearHistogramContinuation()
        }
        return stream
    }

    private func clearFrameContinuation() {
        stateLock.lock()
        frameContinuation = nil
        stateLock.unlock()
    }

    private func clearHistogramContinuation() {
        stateLock.lock()
        histogramContinuation = nil
        stateLock.unlock()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (runs on `sampleQueue`)

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let now = CACurrentMediaTime()
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)

        // 1. Zero-copy Metal frame for the 60 fps live viewfinder.
        if let frame = makeFrameTextures(from: pixelBuffer, timestamp: now) {
            stateLock.lock()
            latestFrame = frame
            let target = frameContinuation
            stateLock.unlock()
            target?.yield(frame)
        }

        // 2. Throttled ~6 fps luminance histogram from the very same callback.
        let shouldSampleHistogram: Bool = {
            stateLock.lock()
            defer { stateLock.unlock() }
            let allowed = LiveHistogramMath.shouldSample(now: now, lastSampleTime: lastHistogramSampleTime)
            if allowed {
                lastHistogramSampleTime = now
            }
            return allowed
        }()
        guard shouldSampleHistogram,
              format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let baseAddress = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0) else { return }
        let width = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let height = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let bytesPerRow = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let bins = LiveHistogramMath.histogram(
            yPlane: UnsafeRawPointer(baseAddress),
            width: width,
            height: height,
            bytesPerRow: bytesPerRow
        )
        stateLock.lock()
        latestHistogram = bins
        let target = histogramContinuation
        stateLock.unlock()
        target?.yield(bins)
    }

    /// Wraps the Y and CbCr planes of a 420 YCbCr pixel buffer into cached Metal textures.
    private func makeFrameTextures(from pixelBuffer: CVPixelBuffer, timestamp: TimeInterval) -> LiveFrameTextures? {
        stateLock.lock()
        let cache = textureCache
        let device = metalDevice
        stateLock.unlock()
        guard let cache else { return nil }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return nil
        }
        let lumaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let lumaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        guard lumaWidth > 0, lumaHeight > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }

        var yImage: CVMetalTexture?
        let yStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .r8Unorm,
            lumaWidth,
            lumaHeight,
            0,
            &yImage
        )
        var cbcrImage: CVMetalTexture?
        let cbcrStatus = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .rg8Unorm,
            chromaWidth,
            chromaHeight,
            1,
            &cbcrImage
        )
        guard yStatus == kCVReturnSuccess, cbcrStatus == kCVReturnSuccess,
              let yImage, let cbcrImage,
              let yTexture = CVMetalTextureGetTexture(yImage),
              let cbcrTexture = CVMetalTextureGetTexture(cbcrImage) else {
            return nil
        }
        _ = device
        stateLock.lock()
        frameIndex &+= 1
        let index = frameIndex
        stateLock.unlock()
        return LiveFrameTextures(
            yImage: yImage,
            cbcrImage: cbcrImage,
            yTexture: yTexture,
            cbcrTexture: cbcrTexture,
            isFullRange: format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            width: lumaWidth,
            height: lumaHeight,
            timestamp: timestamp,
            frameIndex: index
        )
    }
}
