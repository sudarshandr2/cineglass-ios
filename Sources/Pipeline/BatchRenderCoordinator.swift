import Foundation

/// One item in a serial batch render / mass edit run.
struct BatchRenderItem: Equatable, Sendable {
    let id: String
    /// `true` when this item needs optical lens / depth rendering (requires Depth Pro 2).
    let requiresDepth: Bool
}

/// Generation-safe batch progress snapshot.
struct BatchRenderProgress: Equatable, Sendable {
    let completed: Int
    let total: Int
    let failedCount: Int

    var currentIndex: Int { min(completed + 1, max(total, 1)) }
    var isFinished: Bool { completed >= total }
    var succeededCount: Int { max(completed - failedCount, 0) }
}

/// Injectable depth-model lifecycle so the coordinator can load the model once per batch and
/// always unload it on completion or cancellation. Live hooks use `DepthPro2CoreMLEstimator`.
struct BatchDepthLifecycle: Sendable {
    let load: @Sendable () async throws -> Void
    let unload: @Sendable () async -> Void

    static let live = BatchDepthLifecycle(
        load: {
            _ = await DepthPro2CoreMLEstimator.shared.prepareBatchDepthModel()
        },
        unload: {
            await DepthPro2CoreMLEstimator.shared.unloadModel()
        }
    )

    static let noop = BatchDepthLifecycle(
        load: {},
        unload: {}
    )
}

/// Per-item runner supplied by the Gallery (actual Photos/vault renderer) or by tests (mock).
@MainActor
protocol BatchRenderRunner: AnyObject, Sendable {
    func render(itemID: String, requiresDepth: Bool) async throws
    func purgeBetweenItems() async
}

/// Canonical serial batch owner (Stage 12B): processes strictly one photo at a time, reuses the
/// runner's single render pipeline, purges intermediate caches between photos, loads Depth Pro 2
/// once for the entire batch when any item needs optical depth, and always unloads it on
/// completion or cancellation. Never runs parallel full-resolution renders.
actor BatchRenderCoordinator {
    private let depthLifecycle: BatchDepthLifecycle
    private var generation = 0

    init(depthLifecycle: BatchDepthLifecycle = .live) {
        self.depthLifecycle = depthLifecycle
    }

    /// Runs `items` serially. Checks `Task.isCancelled` before loading depth, before every item,
    /// after every render and after cache purges so cancellation stops promptly.
    @discardableResult
    func run(
        items: [BatchRenderItem],
        runner: any BatchRenderRunner,
        onProgress: @escaping @MainActor @Sendable (BatchRenderProgress) -> Void
    ) async -> BatchRenderProgress {
        generation += 1
        let token = generation
        var progress = BatchRenderProgress(completed: 0, total: items.count, failedCount: 0)
        guard !items.isEmpty else {
            await onProgress(progress)
            return progress
        }
        guard !Task.isCancelled else {
            await onProgress(progress)
            return progress
        }

        let needsDepth = items.contains(where: \.requiresDepth)
        var depthLoaded = false
        if needsDepth {
            do {
                try await depthLifecycle.load()
                depthLoaded = true
            } catch {
                progress = BatchRenderProgress(completed: 0, total: items.count, failedCount: items.count)
                await onProgress(progress)
                return progress
            }
        }

        await onProgress(progress)
        for item in items {
            guard token == generation, !Task.isCancelled else { break }
            do {
                try await runner.render(itemID: item.id, requiresDepth: item.requiresDepth)
                progress = BatchRenderProgress(
                    completed: progress.completed + 1,
                    total: items.count,
                    failedCount: progress.failedCount
                )
            } catch is CancellationError {
                break
            } catch {
                if Task.isCancelled { break }
                progress = BatchRenderProgress(
                    completed: progress.completed + 1,
                    total: items.count,
                    failedCount: progress.failedCount + 1
                )
            }
            await runner.purgeBetweenItems()
            if token == generation {
                await onProgress(progress)
            }
        }

        // Teardown runs on every exit path (completion, item failure, cancellation).
        if depthLoaded {
            await depthLifecycle.unload()
        }
        if token == generation {
            await onProgress(progress)
        }
        return progress
    }
}
