import Foundation

/// Watchdog wrapper that bounds blocking depth-model work so Darkroom never hangs on
/// `"Rendering preview…"` when CoreML stalls or a stateful `w4` graph fails to compile.
///
/// Interactive Preview gets a 15 s budget; Full Export gets 35 s. A timeout throws
/// `DepthEstimationError.timedOut`, which the estimator surfaces as a non-blocking status and
/// converts into `NativeDepthFallback` (`AVDepthData` / metric plane).
enum DepthInferenceWatchdog {
    static let interactiveTimeoutSeconds: Double = 15
    static let fullExportTimeoutSeconds: Double = 35

    static func timeoutSeconds(for qualityMode: DepthPro2QualityMode) -> Double {
        switch qualityMode {
        case .standard: interactiveTimeoutSeconds
        case .ultraExport: fullExportTimeoutSeconds
        }
    }

    private enum Race<T: Sendable>: Sendable {
        case value(T)
        case failure(DepthEstimationError)
        case cancelled
        case timeout
    }

    /// Races `operation` against a timeout. The first result wins; the slower child is cancelled.
    static func run<T: Sendable>(
        timeoutSeconds: Double,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let fallbackTimeout = interactiveTimeoutSeconds
        let bounded = max(timeoutSeconds.isFinite ? timeoutSeconds : fallbackTimeout, 0.001)
        let outcome = await withTaskGroup(of: Race<T>.self, returning: Race<T>.self) { group in
            group.addTask {
                do {
                    return .value(try await operation())
                } catch let error as DepthEstimationError {
                    return .failure(error)
                } catch is CancellationError {
                    return .cancelled
                } catch {
                    return .failure(.inferenceFailed(error.localizedDescription))
                }
            }
            group.addTask {
                do {
                    try await Task.sleep(for: .seconds(bounded))
                } catch {
                    return .cancelled
                }
                return .timeout
            }
            let first = await group.next() ?? .timeout
            group.cancelAll()
            return first
        }
        switch outcome {
        case .value(let value):
            return value
        case .failure(let error):
            throw error
        case .cancelled:
            throw CancellationError()
        case .timeout:
            throw DepthEstimationError.timedOut(bounded)
        }
    }
}
