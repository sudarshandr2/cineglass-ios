import AVFoundation
import Foundation

/// Dedicated serial queue required to isolate blocking `AVCaptureSession` work from Swift's
/// cooperative thread pool.
///
/// `AVCaptureSession.startRunning()`, `stopRunning()` and `beginConfiguration()` /
/// `commitConfiguration()` are synchronous, potentially multi-hundred-millisecond operations.
/// Running them directly on an actor's cooperative executor starves other app tasks (Settings,
/// Darkroom, Model Installer, manual lens buttons) while the camera binds on a physical iPhone.
///
/// This is an intentional, justified `DispatchQueue` (the camera session lifecycle queue):
/// AVFoundation's session lifecycle is callback/queue based and `startRunning()` cannot be
/// cancelled or suspended, so a dedicated FIFO queue is the only way to keep `MainActor` and the
/// cooperative pool responsive. Every session mutation is funnelled through `run(_:)`; no UI hop
/// and no state mutation ever happens on this queue except the boxed AVFoundation work itself.
final class CameraSessionQueue: @unchecked Sendable {
    static let shared = CameraSessionQueue()

    private let queue: DispatchQueue

    /// Underlying serial queue for callbacks that AVFoundation requires on a dispatch queue
    /// (e.g. `AVCaptureSessionDeferredStartDelegate`), keeping them off the cooperative pool.
    var callbackQueue: DispatchQueue { queue }

    init(label: String = "com.cineglass.camera.session") {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Runs one synchronous AVFoundation session/config operation on the serial session queue and
    /// resumes the caller through a checked continuation when it returns.
    func run<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try operation())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
