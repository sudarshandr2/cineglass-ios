import Foundation

/// Dedicated serial queue required to isolate blocking CoreML work from Swift's cooperative
/// thread pool.
///
/// Depth Pro 2's `MLModel(contentsOf:configuration:)`, `model.makeState()` and
/// `model.prediction(from:using:)` are synchronous and can block for hundreds of milliseconds (or
/// compile multi-hundred-megabyte graphs). Running them on the cooperative pool starves the
/// Darkroom preview loop and freezes the UI. This is an intentional, justified `DispatchQueue`
/// alongside `LiveHistogramTap`'s sample-buffer queue: every blocking CoreML call runs FIFO on this
/// single queue through `run(_:)`, and only `Sendable` values cross the continuation boundary.
final class DepthPro2WorkerQueue: @unchecked Sendable {
    static let shared = DepthPro2WorkerQueue()

    private let queue: DispatchQueue

    init(label: String = "com.cineglass.depthpro2.worker") {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Runs one synchronous CoreML operation on the serial worker queue.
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
