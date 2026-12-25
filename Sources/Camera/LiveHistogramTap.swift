import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore

/// Low-resolution, throttled luminance tap (~6 fps max) attached to the actor-owned capture
/// session as an `AVCaptureVideoDataOutput`.
///
/// It reads only the Y plane of 420 bi-planar frames on a private serial callback queue and
/// publishes 64 normalized bins through an `AsyncStream`, so `AVCaptureVideoPreviewLayer` keeps
/// its full 60 fps HDR cadence and the MainActor never touches pixels.
///
/// This is the **only** `DispatchQueue` in CineGlass: `AVCaptureVideoDataOutput` requires a
/// serial dispatch queue for `setSampleBufferDelegate(_:queue:)`. The queue is `.utility`, is
/// never used for UI hops, and all sampling state is confined to it.
final class LiveHistogramTap: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let output = AVCaptureVideoDataOutput()

    /// Serial callback queue required by `AVCaptureVideoDataOutput.setSampleBufferDelegate`.
    private let sampleQueue = DispatchQueue(label: "com.cineglass.live-histogram", qos: .utility)

    private let stateLock = NSLock()
    private var continuation: AsyncStream<[Float]>.Continuation?
    private var latestBins: [Float]?

    /// Only read/written from `sampleQueue` (serial), so no additional lock is needed.
    private var lastSampleTime: TimeInterval = 0
    private(set) var isAttached = false

    /// Adds the video data output to the session. Called only from `CameraActor` while the
    /// session is inside its `beginConfiguration()` / `commitConfiguration()` block.
    func configure(with session: AVCaptureSession) {
        guard !isAttached, session.canAddOutput(output) else { return }
        output.alwaysDiscardsLateVideoFrames = true
        let preferredFormats: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ]
        if let format = preferredFormats.first(where: { output.availableVideoPixelFormatTypes.contains($0) }) {
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(format)]
        }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: sampleQueue)
        isAttached = true
    }

    /// Detaches the video-data output while rolling back to the safe `.photo` session.
    /// Called only from `CameraActor` inside its `beginConfiguration()` / `commitConfiguration()` block.
    func detach(from session: AVCaptureSession) {
        if session.outputs.contains(output) {
            session.removeOutput(output)
        }
        output.setSampleBufferDelegate(nil, queue: nil)
        isAttached = false
    }

    /// Finishes any open histogram stream while keeping the video data output attached to the
    /// session (so a later `stop()` / `start()` cycle reuses the configured session without
    /// mutating it outside a configuration block). `makeStream()` opens a fresh stream afterwards.
    func finishStreams() {
        stateLock.lock()
        let openContinuation = continuation
        continuation = nil
        stateLock.unlock()
        openContinuation?.finish()
    }

    /// Opens a new 64-bin histogram stream, seeded with the most recent frame when available.
    /// A previous stream (if any) is finished so only one subscriber ever exists.
    func makeStream() -> AsyncStream<[Float]> {
        let (stream, newContinuation) = AsyncStream<[Float]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        stateLock.lock()
        let previous = continuation
        continuation = newContinuation
        let seed = latestBins
        stateLock.unlock()
        previous?.finish()
        if let seed {
            newContinuation.yield(seed)
        }
        newContinuation.onTermination = { [weak self] _ in
            self?.clearContinuation()
        }
        return stream
    }

    private func clearContinuation() {
        stateLock.lock()
        continuation = nil
        stateLock.unlock()
    }

    // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (runs on `sampleQueue`)

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = CACurrentMediaTime()
        guard LiveHistogramMath.shouldSample(now: now, lastSampleTime: lastSampleTime) else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange else {
            return
        }
        lastSampleTime = now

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
        publish(bins)
    }

    private func publish(_ bins: [Float]) {
        stateLock.lock()
        latestBins = bins
        let target = continuation
        stateLock.unlock()
        target?.yield(bins)
    }
}
