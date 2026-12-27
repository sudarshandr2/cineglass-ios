import AVFoundation
import Foundation

/// Stage 9C: bridges `AVCaptureSessionDeferredStartDelegate` callbacks into a `Sendable`
/// closure. The base observer is available on iOS 18; the iOS 26-only protocol conformance lives
/// in `DeferredStartDelegateBridge`, which is created lazily only inside `#available(iOS 26.0, *)`
/// and retained by this observer for the lifetime of the session delegate registration.
final class DeferredStartObserver: NSObject, @unchecked Sendable {
    private let lock = NSLock()
    private var didRunHandler: (@Sendable () -> Void)?
    private var delegateBridge: AnyObject?

    func setDidRun(_ handler: @escaping @Sendable () -> Void) {
        lock.lock()
        didRunHandler = handler
        lock.unlock()
    }

    fileprivate func notifyDidRun() {
        lock.lock()
        let handler = didRunHandler
        lock.unlock()
        handler?()
    }

    /// Creates (and retains) the iOS 26 deferred-start delegate bridge.
    @available(iOS 26.0, *)
    func makeSessionDelegate() -> any AVCaptureSessionDeferredStartDelegate {
        lock.lock()
        if let existing = delegateBridge as? DeferredStartDelegateBridge {
            lock.unlock()
            return existing
        }
        let bridge = DeferredStartDelegateBridge(observer: self)
        delegateBridge = bridge
        lock.unlock()
        return bridge
    }
}

/// iOS 26-only `AVCaptureSessionDeferredStartDelegate` implementation.
@available(iOS 26.0, *)
private final class DeferredStartDelegateBridge: NSObject, AVCaptureSessionDeferredStartDelegate {
    private weak var observer: DeferredStartObserver?

    init(observer: DeferredStartObserver) {
        self.observer = observer
    }

    func sessionWillRunDeferredStart(_ session: AVCaptureSession) {
        // The photo output is about to initialize; nothing to allocate here.
    }

    func sessionDidRunDeferredStart(_ session: AVCaptureSession) {
        observer?.notifyDidRun()
    }
}
