import Foundation

/// Unchecked transfer box for non-`Sendable` references (AVFoundation / CoreML objects) that are
/// strictly confined to one dedicated serial queue (`CameraSessionQueue` / `DepthPro2WorkerQueue`).
///
/// Swift 6 cannot prove that `AVCaptureSession`, `AVCaptureDevice`, `MLModel` or `MLState` are
/// thread-safe. CineGlass never shares them across queues or with `MainActor`: each reference is
/// boxed only so it can cross into the single serial dispatch queue that owns it, and every access
/// on the other side happens in FIFO order on that queue.
final class QueueConfinedBox<Value>: @unchecked Sendable {
    let value: Value

    init(_ value: Value) {
        self.value = value
    }
}
