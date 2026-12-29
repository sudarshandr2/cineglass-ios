import Foundation

/// Lightweight summary of the most recent capture, surfaced as the thumbnail accessibility value.
struct CaptureSummary: Sendable, Equatable {
    let timestamp: Date
    /// Compact one-line capture summary (DNG/HEIF bytes, depth, film stock + render time).
    let summaryText: String

    init(payload: CapturedFramePayload) {
        self.init(
            timestamp: payload.timestamp,
            payload: payload,
            heifByteCount: payload.heifByteCount,
            filmStockBadge: nil,
            renderMilliseconds: nil
        )
    }

    /// Captures wired through the Stage 6 `MasterRenderCoordinator` (optical + film).
    /// `filmStock == nil` = explicit Film: None — the badge reads `None`, never a placeholder stock.
    init(payload: CapturedFramePayload, filmStock: FilmStockProfile?, master: MasterRenderResult) {
        self.init(
            timestamp: payload.timestamp,
            payload: payload,
            heifByteCount: master.encodedData?.count ?? payload.heifByteCount,
            filmStockBadge: filmStock?.shortBadge ?? CameraNoneSelection.displayName,
            renderMilliseconds: master.totalMilliseconds
        )
    }

    init(payload: CapturedFramePayload, filmStock: FilmStockProfile, render: FilmRenderOutput) {
        self.init(
            timestamp: payload.timestamp,
            payload: payload,
            heifByteCount: render.encodedData?.count ?? payload.heifByteCount,
            filmStockBadge: filmStock.shortBadge,
            renderMilliseconds: render.renderMilliseconds
        )
    }

    /// Stage 9A Process Zero capture: untouched Bayer DNG + pure linear Process Zero HEIF.
    init(payload: CapturedFramePayload, processZero: ProcessZeroRenderOutput) {
        self.init(
            timestamp: payload.timestamp,
            payload: payload,
            heifByteCount: processZero.encodedData?.count ?? payload.heifByteCount,
            filmStockBadge: "P0",
            renderMilliseconds: processZero.renderMilliseconds
        )
    }

    /// Stage 9A direct Apple capture (untouched ProRAW Max DNG or Apple Max HEIF/JPEG).
    init(payload: CapturedFramePayload, directMode mode: CaptureProcessingMode) {
        self.init(
            timestamp: payload.timestamp,
            payload: payload,
            heifByteCount: payload.heifByteCount,
            filmStockBadge: mode == .appleProRAW ? "PRORAW" : "APPLE",
            renderMilliseconds: nil
        )
    }

    private init(
        timestamp: Date,
        payload: CapturedFramePayload,
        heifByteCount: Int,
        filmStockBadge: String?,
        renderMilliseconds: Double?
    ) {
        self.timestamp = timestamp
        let rawKilobytes = payload.rawByteCount / 1024
        let heifKilobytes = heifByteCount / 1024
        let rawText = payload.hasRaw ? "\(rawKilobytes) KB" : "—"
        let heifText = heifByteCount > 0 ? "\(heifKilobytes) KB" : "—"
        let depthText = payload.hasDepth ? "yes" : "no"
        let base = "DNG \(rawText) · HEIF \(heifText) · Depth \(depthText)"
        if let filmStockBadge, let renderMilliseconds {
            self.summaryText = "\(filmStockBadge) · \(Int(renderMilliseconds.rounded())) ms · \(base)"
        } else {
            self.summaryText = base
        }
    }
}
