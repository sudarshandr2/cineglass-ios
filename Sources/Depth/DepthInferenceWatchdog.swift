import Foundation

/// Watchdog wrapper that bounds blocking depth-model work so Darkroom never hangs on
/// `"Rendering preview…"` when CoreML stalls or a stateful `w4` graph fails to compile.
///
/// Interactive Preview gets a 15 s budget; Full Export gets 35 s. A timeout throws
/// `DepthEstimationError.timedOut`, which the estimator surfaces as a non-blocking status and
/// converts into `NativeDepthFallback` (`AVDepthData` / metric plane).
///
/// Stage 9B-Fix-2B: the race no longer wraps the blocking CoreML worker operation in a
/// `withTaskGroup`. `MLModel(contentsOf:)` / `model.makeState()` / `prediction(from:using:)`
/// cannot be cancelled once started, so a task group would wait for the stuck child before
/// returning and the watchdog would never actually bound the wait — the exact capture hang seen
/// inside `renderAndSaveFilmV2`. The race now resolves ONE lock-protected checked continuation
/// from whichever side finishes first, so a stalled CoreML call returns `timedOut` promptly.
/// `onTimeout` / `onLateFinish` let the estimator mark its serial worker queue as stalled until
/// the abandoned operation finally returns (or clear the mark when it does).
enum DepthInferenceWatchdog {
    static let interactiveTimeoutSeconds: Double = 15
    static let fullExportTimeoutSeconds: Double = 35

    static func timeoutSeconds(for qualityMode: DepthPro2QualityMode) -> Double {
        switch qualityMode {
        case .standard: interactiveTimeoutSeconds
        case .ultraExport: fullExportTimeoutSeconds
        }
    }

    /// First-wins race resolution: exactly one of the operation task, the timeout timer, or task
    /// cancellation resumes the parked continuation; any later result is reported as "late".
    private final class RaceBox<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, any Error>?
        private var pending: Result<T, any Error>?
        private var resolved = false

        func park(_ continuation: CheckedContinuation<T, any Error>) {
            lock.lock()
            if let pending {
                self.pending = nil
                lock.unlock()
                continuation.resume(with: pending)
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        /// Returns `true` only for the first resolution.
        ///
        /// `beforeResume` runs synchronously INSIDE the winning critical section — i.e. before the
        /// parked continuation is resumed — so a caller that receives `.timedOut` is guaranteed
        /// that `onTimeout` has already run, and an abandoned operation's late finish can never
        /// overtake the timeout mark.
        @discardableResult
        func resolve(
            _ result: Result<T, any Error>,
            beforeResume: (@Sendable () -> Void)? = nil
        ) -> Bool {
            lock.lock()
            guard !resolved else {
                lock.unlock()
                return false
            }
            resolved = true
            beforeResume?()
            let parked = continuation
            continuation = nil
            if parked == nil {
                pending = result
            }
            lock.unlock()
            parked?.resume(with: result)
            return true
        }
    }

    /// Races `operation` against a timeout without waiting for a non-cancellable operation.
    ///
    /// - Parameters:
    ///   - onTimeout: Called synchronously once when the deadline wins while `operation` is still
    ///     running (before the caller resumes with `.timedOut`).
    ///   - onLateFinish: Called once when the abandoned operation eventually returns, strictly
    ///     after any `onTimeout` mark.
    static func run<T: Sendable>(
        timeoutSeconds: Double,
        onTimeout: (@Sendable () -> Void)? = nil,
        onLateFinish: (@Sendable () -> Void)? = nil,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let fallbackTimeout = interactiveTimeoutSeconds
        let bounded = max(timeoutSeconds.isFinite ? timeoutSeconds : fallbackTimeout, 0.001)
        let box = RaceBox<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                box.park(continuation)
                let timerTask = Task {
                    do {
                        try await Task.sleep(for: .seconds(bounded))
                    } catch {
                        return
                    }
                    // `onTimeout` runs inside the winning critical section, before the caller resumes.
                    box.resolve(
                        .failure(DepthEstimationError.timedOut(bounded)),
                        beforeResume: onTimeout
                    )
                }
                // Unstructured child is deliberate: the blocking worker operation is not
                // cancellable, so the caller must stop waiting the moment the deadline wins.
                Task {
                    do {
                        let value = try await operation()
                        if box.resolve(.success(value)) {
                            timerTask.cancel()
                        } else {
                            onLateFinish?()
                        }
                    } catch {
                        if box.resolve(.failure(error)) {
                            timerTask.cancel()
                        } else {
                            onLateFinish?()
                        }
                    }
                }
            }
        } onCancel: {
            box.resolve(.failure(CancellationError()))
        }
    }
}
