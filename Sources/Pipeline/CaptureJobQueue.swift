import Foundation

/// Errors raised while spilling a captured payload to disk for the background capture queue.
enum CaptureJobQueueError: LocalizedError, Sendable, Equatable {
    case spillFailed(String)
    case payloadUnavailable

    var errorDescription: String? {
        switch self {
        case .spillFailed(let detail): "Could not stage the capture for background processing: \(detail)"
        case .payloadUnavailable: "The staged capture payload is no longer available on disk."
        }
    }
}

/// Persisted manifest for one staged capture job: capture metadata, pixel dimensions and the
/// exact `FramingGeometry` snapshot used for the shot.
struct CaptureJobManifest: Sendable, Codable, Equatable {
    let id: UUID
    let createdAt: Date
    let mode: CaptureProcessingMode
    let metadata: CaptureMetadata
    let pixelWidth: Int
    let pixelHeight: Int
    let framing: FramingGeometry
}

/// Stage 9C decoupled background capture queue.
///
/// The shutter task captures a photo, writes the RAW/HEIF/depth buffers + capture metadata +
/// `FramingGeometry` snapshot into a per-job temp directory, and enqueues the job. The shutter
/// is unlocked immediately. Jobs execute strictly FIFO with **max concurrency = 1** so
/// Depth Pro 2 + Optical 23 + Film V2 never overlap in RAM. Each temp directory is deleted on
/// completion or failure, and `activeJobCount` / `pendingCount` / `currentProgress` (0...1) are
/// published for the viewfinder thumbnail progress ring + pending badge.
actor CaptureJobQueue {
    struct Snapshot: Sendable, Equatable {
        /// 1 while one job is executing, otherwise 0.
        let activeJobCount: Int
        /// Total unfinished jobs (active + waiting).
        let pendingCount: Int
        /// Current job progress in `0...1`.
        let currentProgress: Double
    }

    typealias ProgressHandler = @Sendable (Double) async -> Void
    typealias Work = @Sendable (Handle, @escaping ProgressHandler) async throws -> Void

    /// Handle passed to the job processor: spilled file URLs + persisted manifest.
    struct Handle: Sendable {
        let id: UUID
        let manifest: CaptureJobManifest
        let directory: URL
        let rawURL: URL?
        let companionURL: URL?
        let depthURL: URL?

        /// Reads the spilled payload back into the in-memory `CapturedFramePayload` shape used by
        /// the render coordinators.
        func loadPayload() throws -> CapturedFramePayload {
            let raw = try rawURL.map { try Data(contentsOf: $0) }
            let companion = try companionURL.map { try Data(contentsOf: $0) }
            let depth = try depthURL.map { try Data(contentsOf: $0) }
            guard raw != nil || companion != nil || depth != nil else {
                throw CaptureJobQueueError.payloadUnavailable
            }
            return CapturedFramePayload(
                rawDNGData: raw,
                heifData: companion,
                depthMapData: depth,
                metadata: manifest.metadata,
                pixelWidth: manifest.pixelWidth,
                pixelHeight: manifest.pixelHeight
            )
        }
    }

    private struct Job: Sendable {
        let handle: Handle
        let work: Work
    }

    private let rootDirectory: URL
    private var waiting: [Job] = []
    private var active: Job?
    private var isPumping = false
    private var currentProgress: Double = 0
    private var snapshotHandler: (@Sendable (Snapshot) -> Void)?

    init(rootDirectory: URL? = nil) {
        let root = rootDirectory
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("CineGlassCaptureJobs", isDirectory: true)
        self.rootDirectory = root
    }

    func setSnapshotHandler(_ handler: @escaping @Sendable (Snapshot) -> Void) {
        snapshotHandler = handler
        handler(snapshotLocked())
    }

    func snapshot() -> Snapshot {
        snapshotLocked()
    }

    private func snapshotLocked() -> Snapshot {
        Snapshot(
            activeJobCount: active == nil ? 0 : 1,
            pendingCount: waiting.count + (active == nil ? 0 : 1),
            currentProgress: currentProgress
        )
    }

    private func publish() {
        snapshotHandler?(snapshotLocked())
    }

    /// Spills the captured buffers + metadata + framing snapshot to a temp directory and appends
    /// the job to the FIFO queue. Returns immediately after spill (the queue pumps on its own).
    @discardableResult
    func enqueue(
        payload: CapturedFramePayload,
        mode: CaptureProcessingMode,
        framing: FramingGeometry,
        unlockMs: Int,
        work: @escaping Work
    ) throws -> (id: UUID, snapshot: Snapshot) {
        let id = UUID()
        let createdAt = Date()
        let directory = rootDirectory.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var rawURL: URL?
            if let raw = payload.rawDNGData {
                let url = directory.appendingPathComponent("raw.dng")
                try raw.write(to: url, options: .atomic)
                rawURL = url
            }
            var companionURL: URL?
            if let companion = payload.heifData {
                let url = directory.appendingPathComponent("companion.bin")
                try companion.write(to: url, options: .atomic)
                companionURL = url
            }
            var depthURL: URL?
            if let depth = payload.depthMapData {
                let url = directory.appendingPathComponent("depth.bin")
                try depth.write(to: url, options: .atomic)
                depthURL = url
            }
            let manifest = CaptureJobManifest(
                id: id,
                createdAt: createdAt,
                mode: mode,
                metadata: payload.metadata,
                pixelWidth: payload.pixelWidth,
                pixelHeight: payload.pixelHeight,
                framing: framing
            )
            let manifestData = try JSONEncoder().encode(manifest)
            try manifestData.write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)

            let handle = Handle(
                id: id,
                manifest: manifest,
                directory: directory,
                rawURL: rawURL,
                companionURL: companionURL,
                depthURL: depthURL
            )
            waiting.append(Job(handle: handle, work: work))
            let current = snapshotLocked()
            AppSessionLogger.shared.log(
                .capture,
                "queue:enqueued id=\(id.uuidString) pending=\(current.pendingCount) unlockMs=\(unlockMs)",
                flushImmediately: true
            )
            publish()
            if !isPumping {
                isPumping = true
                Task { await self.pump() }
            }
            return (id, current)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw CaptureJobQueueError.spillFailed(error.localizedDescription)
        }
    }

    private func pump() async {
        while !waiting.isEmpty {
            let job = waiting.removeFirst()
            active = job
            currentProgress = 0
            publish()
            let handle = job.handle
            let start = ContinuousClock.now
            AppSessionLogger.shared.log(
                .capture,
                "queue:start id=\(handle.id.uuidString)",
                flushImmediately: true
            )
            let progress: ProgressHandler = { [weak self] value in
                let clamped = value.isFinite ? min(max(value, 0), 1) : 0
                await self?.updateProgress(clamped, jobID: handle.id)
            }
            do {
                try await job.work(handle, progress)
            } catch {
                AppSessionLogger.shared.log(
                    .capture,
                    level: .error,
                    "queue:failed id=\(handle.id.uuidString) \(error.localizedDescription)",
                    flushImmediately: true
                )
            }
            try? FileManager.default.removeItem(at: handle.directory)
            let elapsedMs = Int(Self.milliseconds(from: start, to: ContinuousClock.now).rounded())
            active = nil
            currentProgress = 0
            let current = snapshotLocked()
            AppSessionLogger.shared.log(
                .capture,
                "queue:done id=\(handle.id.uuidString) totalMs=\(elapsedMs) remaining=\(current.pendingCount)",
                flushImmediately: true
            )
            publish()
        }
        isPumping = false
    }

    private func updateProgress(_ value: Double, jobID: UUID) {
        // Ignore late progress callbacks from a finished job, and keep progress monotonic
        // within the active job so out-of-order notifications never move the ring backwards.
        guard active?.handle.id == jobID else { return }
        currentProgress = max(currentProgress, min(max(value, 0), 1))
        publish()
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
