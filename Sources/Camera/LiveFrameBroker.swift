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

/// One downsampled display-sRGB `[0, 1]` float16 RGB live frame for the Live View Depth
/// Experiment Lab neural approaches (Depth Pro 2 S 640×360 / Compact 288×384).
struct LiveDepthInputFrame: @unchecked Sendable {
    let width: Int
    let height: Int
    /// Row-major RGB float16, display-referred sRGB clamped to `[0, 1]`.
    let rgb: [Float16]
    let timestamp: TimeInterval
    let frameIndex: UInt64
}

/// One zero-copy hardware depth map wrapped as an `r32Float` Metal texture (depth in meters).
struct LiveDepthTextures: @unchecked Sendable {
    let depthImage: CVMetalTexture
    let texture: MTLTexture
    let width: Int
    let height: Int
    let timestamp: TimeInterval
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
final class LiveFrameBroker: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureDepthDataOutputDelegate, @unchecked Sendable {
    let output = AVCaptureVideoDataOutput()
    /// Stage — Live View Depth Experiment Lab Approach 3: direct hardware depth output.
    let depthOutput = AVCaptureDepthDataOutput()

    /// Serial callback queue required by `AVCaptureVideoDataOutput.setSampleBufferDelegate` and
    /// `AVCaptureDepthDataOutput` delegate callbacks. Documented GCD exception alongside
    /// `CameraSessionQueue` and `DepthPro2WorkerQueue`.
    private let sampleQueue = DispatchQueue(label: "com.cineglass.live-frame-broker", qos: .userInitiated)
    private let stateLock = NSLock()
    private var frameContinuation: AsyncStream<LiveFrameTextures>.Continuation?
    private var histogramContinuation: AsyncStream<[Float]>.Continuation?
    private var liveDepthInputContinuation: AsyncStream<LiveDepthInputFrame>.Continuation?
    private var depthContinuation: AsyncStream<LiveDepthTextures>.Continuation?
    private var latestFrame: LiveFrameTextures?
    private var latestHistogram: [Float]?
    private var latestLiveDepthInput: LiveDepthInputFrame?
    private var latestDepthTextures: LiveDepthTextures?
    private var liveDepthInputWidth: Int?
    private var liveDepthInputHeight: Int?
    private var lastLiveDepthInputTime: TimeInterval = 0
    private var frameIndex: UInt64 = 0
    private var lastHistogramSampleTime: TimeInterval = 0
    private var isAttached = false
    private var isDepthAttached = false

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
        detachDepth(from: session)
        stateLock.lock()
        isAttached = false
        stateLock.unlock()
    }

    /// Attaches the direct hardware depth output (`r32Float` meters) inside a session
    /// configuration block. Returns `false` when the session rejects the output.
    @discardableResult
    func configureDepth(with session: AVCaptureSession) -> Bool {
        stateLock.lock()
        let already = isDepthAttached
        stateLock.unlock()
        guard !already else { return true }
        guard session.canAddOutput(depthOutput) else { return false }
        depthOutput.isFilteringEnabled = true
        depthOutput.alwaysDiscardsLateDepthData = true
        session.addOutput(depthOutput)
        if let connection = depthOutput.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(0) {
                connection.videoRotationAngle = 0
            }
            if connection.isVideoMirroringSupported {
                connection.isVideoMirrored = false
            }
        }
        depthOutput.setDelegate(self, callbackQueue: sampleQueue)
        stateLock.lock()
        isDepthAttached = true
        stateLock.unlock()
        return true
    }

    /// Detaches the hardware depth output from the session.
    func detachDepth(from session: AVCaptureSession) {
        if session.outputs.contains(depthOutput) {
            session.removeOutput(depthOutput)
        }
        depthOutput.setDelegate(nil, callbackQueue: nil)
        stateLock.lock()
        isDepthAttached = false
        stateLock.unlock()
    }

    /// `true` when the hardware depth output is attached to the session.
    var depthAttached: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isDepthAttached
    }

    /// `true` when the video data output is attached to a session.
    var attached: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return isAttached
    }

    /// Configures the latest-frame-wins neural live-depth input size (`nil` disables conversion
    /// so the default Off mode has zero CPU overhead in the 60 fps sample callback).
    func configureLiveDepthInput(width: Int?, height: Int?) {
        stateLock.lock()
        if let width, let height, width > 0, height > 0 {
            if liveDepthInputWidth != width || liveDepthInputHeight != height {
                latestLiveDepthInput = nil
            }
            liveDepthInputWidth = width
            liveDepthInputHeight = height
        } else {
            liveDepthInputWidth = nil
            liveDepthInputHeight = nil
            latestLiveDepthInput = nil
        }
        stateLock.unlock()
    }

    /// Finishes open preview / histogram streams while keeping the output attached, so background
    /// stop + foreground restart can reuse the configured session without mutating it.
    func finishStreams() {
        stateLock.lock()
        let openFrame = frameContinuation
        let openHistogram = histogramContinuation
        let openLiveDepthInput = liveDepthInputContinuation
        let openDepth = depthContinuation
        frameContinuation = nil
        histogramContinuation = nil
        liveDepthInputContinuation = nil
        depthContinuation = nil
        stateLock.unlock()
        openFrame?.finish()
        openHistogram?.finish()
        openLiveDepthInput?.finish()
        openDepth?.finish()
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

    /// Latest-frame-wins neural depth input stream (display-sRGB float16 RGB at the configured
    /// model input size). Only active while a neural live-depth approach is selected.
    func liveDepthInputs() -> AsyncStream<LiveDepthInputFrame> {
        let (stream, newContinuation) = AsyncStream<LiveDepthInputFrame>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateLock.lock()
        let previous = liveDepthInputContinuation
        liveDepthInputContinuation = newContinuation
        let seed = latestLiveDepthInput
        stateLock.unlock()
        previous?.finish()
        if let seed {
            newContinuation.yield(seed)
        }
        newContinuation.onTermination = { [weak self] _ in
            self?.stateLock.lock()
            self?.liveDepthInputContinuation = nil
            self?.stateLock.unlock()
        }
        return stream
    }

    /// Latest-frame-wins hardware depth texture stream (Approach 3).
    func depthStream() -> AsyncStream<LiveDepthTextures> {
        let (stream, newContinuation) = AsyncStream<LiveDepthTextures>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateLock.lock()
        let previous = depthContinuation
        depthContinuation = newContinuation
        let seed = latestDepthTextures
        stateLock.unlock()
        previous?.finish()
        if let seed {
            newContinuation.yield(seed)
        }
        newContinuation.onTermination = { [weak self] _ in
            self?.stateLock.lock()
            self?.depthContinuation = nil
            self?.stateLock.unlock()
        }
        return stream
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

        // 1b. Live View Depth Experiment Lab neural input (only while a neural approach is active).
        // Throttled to ~15 fps and latest-frame-wins so the 60 fps viewfinder never stalls.
        let depthInputDims: (width: Int, height: Int)? = {
            stateLock.lock()
            defer { stateLock.unlock() }
            guard let width = liveDepthInputWidth, let height = liveDepthInputHeight, width > 0, height > 0 else {
                return nil
            }
            guard now - lastLiveDepthInputTime >= 1.0 / 15.0 else { return nil }
            lastLiveDepthInputTime = now
            return (width, height)
        }()
        if let depthInputDims,
           let depthInput = makeLiveDepthInputFrame(
               from: pixelBuffer,
               targetWidth: depthInputDims.width,
               targetHeight: depthInputDims.height,
               timestamp: now
           ) {
            stateLock.lock()
            latestLiveDepthInput = depthInput
            let target = liveDepthInputContinuation
            stateLock.unlock()
            target?.yield(depthInput)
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

    /// Downsamples the Y/CbCr sample buffer into display-referred sRGB `[0, 1]` float16 RGB for
    /// the live neural depth models (Apple Depth Pro 2 expects `[0, 1]` sRGB, never `[-1, 1]`).
    private func makeLiveDepthInputFrame(
        from pixelBuffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        timestamp: TimeInterval
    ) -> LiveDepthInputFrame? {
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return nil
        }
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let yBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 0),
              let cbcrBase = CVPixelBufferGetBaseAddressOfPlane(pixelBuffer, 1) else {
            return nil
        }
        let lumaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let lumaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let lumaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 0)
        let chromaWidth = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let chromaHeight = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
        let chromaStride = CVPixelBufferGetBytesPerRowOfPlane(pixelBuffer, 1)
        guard lumaWidth > 0, lumaHeight > 0, chromaWidth > 0, chromaHeight > 0 else { return nil }
        let yPlane = yBase.assumingMemoryBound(to: UInt8.self)
        let cbcrPlane = cbcrBase.assumingMemoryBound(to: UInt8.self)
        let isFullRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange

        let outW = max(targetWidth, 1)
        let outH = max(targetHeight, 1)
        var rgb = [Float16](repeating: 0, count: outW * outH * 3)
        let scaleX = Double(lumaWidth) / Double(outW)
        let scaleY = Double(lumaHeight) / Double(outH)
        let chromaScaleX = Double(chromaWidth) / Double(outW)
        let chromaScaleY = Double(chromaHeight) / Double(outH)
        for y in 0..<outH {
            let sy = min(max(Int((Double(y) + 0.5) * scaleY), 0), lumaHeight - 1)
            let cy = min(max(Int((Double(y) + 0.5) * chromaScaleY), 0), chromaHeight - 1)
            let yRow = sy * lumaStride
            let cRow = cy * chromaStride
            let outRow = y * outW * 3
            for x in 0..<outW {
                let sx = min(max(Int((Double(x) + 0.5) * scaleX), 0), lumaWidth - 1)
                let cx = min(max(Int((Double(x) + 0.5) * chromaScaleX), 0), chromaWidth - 1)
                var yValue = Float(yPlane[yRow + sx]) / 255.0
                var cb = Float(cbcrPlane[cRow + cx * 2]) / 255.0 - 0.5
                var cr = Float(cbcrPlane[cRow + cx * 2 + 1]) / 255.0 - 0.5
                if !isFullRange {
                    yValue = (yValue - 16.0 / 255.0) * (255.0 / 219.0)
                    cb = (Float(cbcrPlane[cRow + cx * 2]) / 255.0 - 128.0 / 255.0) * (255.0 / 224.0)
                    cr = (Float(cbcrPlane[cRow + cx * 2 + 1]) / 255.0 - 128.0 / 255.0) * (255.0 / 224.0)
                }
                let r = min(max(yValue + 1.5748 * cr, 0.0), 1.0)
                let g = min(max(yValue - 0.1873 * cb - 0.4681 * cr, 0.0), 1.0)
                let b = min(max(yValue + 1.8556 * cb, 0.0), 1.0)
                rgb[outRow + x * 3] = Float16(r)
                rgb[outRow + x * 3 + 1] = Float16(g)
                rgb[outRow + x * 3 + 2] = Float16(b)
            }
        }
        stateLock.lock()
        let index = frameIndex
        stateLock.unlock()
        return LiveDepthInputFrame(
            width: outW,
            height: outH,
            rgb: rgb,
            timestamp: timestamp,
            frameIndex: index
        )
    }

    // MARK: - AVCaptureDepthDataOutputDelegate (Approach 3 hardware depth, runs on `sampleQueue`)

    func depthDataOutput(
        _ output: AVCaptureDepthDataOutput,
        didOutput depthData: AVDepthData,
        timestamp: CMTime,
        connection: AVCaptureConnection
    ) {
        stateLock.lock()
        let cache = textureCache
        stateLock.unlock()
        guard let cache else { return }
        // Zero-copy GPU texture: native float depth maps wrap directly as r32Float / r16Float;
        // disparity maps are converted to float32 meters by AVFoundation before the Metal wrap.
        // Orientation + viewfinderRect cropping are applied by the live shader's canonical rawUV.
        let converted: AVDepthData
        let metalPixelFormat: MTLPixelFormat
        switch depthData.depthDataType {
        case kCVPixelFormatType_DepthFloat32:
            converted = depthData
            metalPixelFormat = .r32Float
        case kCVPixelFormatType_DepthFloat16:
            converted = depthData
            metalPixelFormat = .r16Float
        default:
            converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
            metalPixelFormat = .r32Float
        }
        let pixelBuffer = converted.depthDataMap
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        guard width > 0, height > 0 else { return }
        var depthImage: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            metalPixelFormat,
            width,
            height,
            0,
            &depthImage
        )
        guard status == kCVReturnSuccess,
              let depthImage,
              let texture = CVMetalTextureGetTexture(depthImage) else {
            return
        }
        let textures = LiveDepthTextures(
            depthImage: depthImage,
            texture: texture,
            width: width,
            height: height,
            timestamp: CACurrentMediaTime()
        )
        stateLock.lock()
        latestDepthTextures = textures
        let target = depthContinuation
        stateLock.unlock()
        target?.yield(textures)
    }

    func depthDataOutput(
        _ output: AVCaptureDepthDataOutput,
        didDrop depthData: AVDepthData,
        timestamp: CMTime,
        connection: AVCaptureConnection,
        reason: AVCaptureOutput.DataDroppedReason
    ) {
        _ = output
        _ = depthData
        _ = timestamp
        _ = connection
        _ = reason
    }
}
