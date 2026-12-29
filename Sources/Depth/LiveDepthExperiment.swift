import Foundation

/// Live View Depth Experiment Lab approaches (Settings → Live View Depth).
///
/// Strict NO-FALLBACK contract: the selected approach either activates exactly itself or is
/// blocked with an explicit reason. It never silently degrades to another approach, another
/// model, or a different depth source.
enum LiveDepthApproach: String, CaseIterable, Codable, Sendable, Identifiable {
    case off = "off"
    /// Stock `depthpro2-s_w4.mlpackage`, `res_640x360`, persistent `w4` `MLState`.
    case depthPro2S = "approach-1-depthpro2-s-640x360"
    /// Custom compact `depthpro2-s-compact_w4.mlpackage` (288×384).
    case compactDepthPro2S = "approach-2-compact-depthpro2-s-288x384"
    /// Direct `AVCaptureDepthDataOutput` from a LiDAR / dual-camera virtual device.
    case hardwareDepth = "approach-3-hardware-depth"

    var id: String { rawValue }

    /// Compact token for `live-depth:...` telemetry lines.
    var logName: String {
        switch self {
        case .off: "off"
        case .depthPro2S: "depthpro2-s-640x360"
        case .compactDepthPro2S: "compact-288x384"
        case .hardwareDepth: "hardware-depth"
        }
    }

    var shortLabel: String {
        switch self {
        case .off: "OFF"
        case .depthPro2S: "A1 · S 640×360"
        case .compactDepthPro2S: "A2 · Compact 288×384"
        case .hardwareDepth: "A3 · Hardware"
        }
    }

    var displayName: String {
        switch self {
        case .off: "Off"
        case .depthPro2S: "Approach 1 · Depth Pro 2 S (640×360)"
        case .compactDepthPro2S: "Approach 2 · Compact Depth Pro 2 S (Custom 288×384)"
        case .hardwareDepth: "Approach 3 · Hardware Depth (LiDAR / Dual-Cam)"
        }
    }

    var summary: String {
        switch self {
        case .off:
            "Zero live depth overhead. Edit/Export Depth still uses Depth Pro 2 + Vision Matting + Optical23."
        case .depthPro2S:
            "Stock depthpro2-s_w4.mlpackage running res_640x360 with a persistent w4 MLState for smooth temporal depth across live frames."
        case .compactDepthPro2S:
            "Custom compact depthpro2-s-compact_w4.mlpackage (288×384) dedicated live slot. Download from HTTPS URL or import a .mlpackage from Files."
        case .hardwareDepth:
            "Native AVCaptureDepthDataOutput from the LiDAR / Triple / Dual-Wide virtual device. Requires processed HEIF 12MP; RAW / 24MP / 48MP show a sharp-preview notice."
        }
    }

    var isNeural: Bool {
        self == .depthPro2S || self == .compactDepthPro2S
    }
}

/// Live depth visualization: bokeh preview or depth heatmap overlay.
enum LiveDepthVisualization: String, CaseIterable, Codable, Sendable, Identifiable {
    case bokeh
    case heatmap

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .bokeh: "Live Bokeh Preview"
        case .heatmap: "Depth Overlay (Heatmap)"
        }
    }
}

/// Dedicated compact live model catalog entry (`depthpro2-s-compact_w4.mlpackage`, 288×384).
struct LiveDepthCompactModel: Sendable, Equatable, Identifiable {
    static let shared = LiveDepthCompactModel()

    let id = "depthpro2-s-compact_w4"
    let modelID = "depthpro2-s-compact_w4"
    let packageDirectoryName = "depthpro2-s-compact_w4.mlpackage"
    let archiveFileName = "depthpro2-s-compact_w4.mlpackage.zip"
    let inputWidth = 288
    let inputHeight = 384
    let title = "Compact Live S (288×384)"
}

/// Why a live-depth approach could not activate. Never implies a fallback — the caller must keep
/// the previous selection and show the prompt / HUD notice.
enum LiveDepthBlockReason: String, Equatable, Sendable {
    case modelMissingS
    case modelMissingCompact
    case hardwareDeviceUnavailable
    case hardwareFormatIncompatible

    var message: String {
        switch self {
        case .modelMissingS:
            "Depth Pro 2 S (51 MB) is not installed. Download it first to test Approach 1."
        case .modelMissingCompact:
            "Compact Live Model (288×384) is not installed. Download from URL or import the `.mlpackage` from Files first."
        case .hardwareDeviceUnavailable:
            "Hardware depth is unavailable on this device. No LiDAR / dual-camera depth device was found."
        case .hardwareFormatIncompatible:
            "Hardware depth unavailable in current format — switch to HEIF 12MP"
        }
    }

    /// Stable token for `live-depth:blocked mode=... reason=...` telemetry.
    var logToken: String {
        switch self {
        case .modelMissingS, .modelMissingCompact: "model-missing"
        case .hardwareDeviceUnavailable: "hardware-unavailable"
        case .hardwareFormatIncompatible: "format-incompatible"
        }
    }

    /// `true` for the non-modal HUD-only hardware format notice (no Settings alert).
    var isHUDNoticeOnly: Bool { self == .hardwareFormatIncompatible }
}

/// Result of requesting one live-depth approach. Strictly one of off / activate / blocked.
enum LiveDepthDecision: Equatable, Sendable {
    case off
    case activate(LiveDepthApproach)
    case blocked(LiveDepthApproach, LiveDepthBlockReason)

    var activatedApproach: LiveDepthApproach? {
        if case .activate(let approach) = self { return approach }
        return nil
    }

    var blockedReason: LiveDepthBlockReason? {
        if case .blocked(_, let reason) = self { return reason }
        return nil
    }
}

/// Live `AVCaptureDepthDataOutput` availability reported by `CameraActor` for Approach 3.
enum HardwareDepthAvailability: Equatable, Sendable {
    case disabled
    case ready
    case unsupportedDevice
    case unsupportedFormat(String)
    case lensUnsupported(String)

    var isReady: Bool { self == .ready }

    /// Non-modal HUD banner text for unavailable hardware depth (nil while ready/disabled).
    var notice: String? {
        switch self {
        case .ready, .disabled:
            return nil
        case .unsupportedDevice:
            return LiveDepthBlockReason.hardwareDeviceUnavailable.message
        case .unsupportedFormat, .lensUnsupported:
            return LiveDepthBlockReason.hardwareFormatIncompatible.message
        }
    }

    var settingsBadge: String {
        switch self {
        case .disabled, .ready: "Hardware Ready"
        case .unsupportedDevice, .unsupportedFormat, .lensUnsupported: "Lens/Format Requirement"
        }
    }
}

/// Pure strict no-fallback decision table for the live View Depth Experiment Lab.
enum LiveDepthSelectionPolicy {
    static func decide(
        requested: LiveDepthApproach,
        isSInstalled: Bool,
        isCompactInstalled: Bool,
        hardwareDepthDeviceAvailable: Bool,
        hardwareDepthFormatCompatible: Bool
    ) -> LiveDepthDecision {
        switch requested {
        case .off:
            return .off
        case .depthPro2S:
            return isSInstalled
                ? .activate(.depthPro2S)
                : .blocked(.depthPro2S, .modelMissingS)
        case .compactDepthPro2S:
            return isCompactInstalled
                ? .activate(.compactDepthPro2S)
                : .blocked(.compactDepthPro2S, .modelMissingCompact)
        case .hardwareDepth:
            guard hardwareDepthDeviceAvailable else {
                return .blocked(.hardwareDepth, .hardwareDeviceUnavailable)
            }
            guard hardwareDepthFormatCompatible else {
                return .blocked(.hardwareDepth, .hardwareFormatIncompatible)
            }
            return .activate(.hardwareDepth)
        }
    }
}

/// Small stateful mirror of the selection policy used by unit tests and the Settings view model:
/// a blocked request leaves the previously active mode untouched and records `lastBlockedReason`.
struct LiveDepthModeController: Equatable, Sendable {
    private(set) var mode: LiveDepthApproach = .off
    private(set) var lastDecision: LiveDepthDecision = .off
    private(set) var lastBlockedReason: LiveDepthBlockReason?
    private(set) var pendingActivation: LiveDepthApproach?

    init(mode: LiveDepthApproach = .off) {
        self.mode = mode
    }

    @discardableResult
    mutating func request(
        _ requested: LiveDepthApproach,
        isSInstalled: Bool,
        isCompactInstalled: Bool,
        hardwareDepthDeviceAvailable: Bool,
        hardwareDepthFormatCompatible: Bool
    ) -> LiveDepthDecision {
        let decision = LiveDepthSelectionPolicy.decide(
            requested: requested,
            isSInstalled: isSInstalled,
            isCompactInstalled: isCompactInstalled,
            hardwareDepthDeviceAvailable: hardwareDepthDeviceAvailable,
            hardwareDepthFormatCompatible: hardwareDepthFormatCompatible
        )
        lastDecision = decision
        switch decision {
        case .off:
            mode = .off
            lastBlockedReason = nil
            pendingActivation = nil
        case .activate(let approach):
            mode = approach
            lastBlockedReason = nil
            pendingActivation = nil
        case .blocked(_, let reason):
            lastBlockedReason = reason
            pendingActivation = reason.isHUDNoticeOnly ? nil : requested
        }
        return decision
    }

    mutating func cancelPending() {
        pendingActivation = nil
    }
}

/// Strict hardware depth format gate: `AVCaptureDepthDataOutput` only runs with processed HEIF
/// 12MP. RAW (Process Zero / Native Film Bayer / ProRAW) and 24/48MP are rejected without ever
/// falling back to a neural model.
enum HardwareDepthCompatibility {
    static func isFormatCompatible(
        mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution
    ) -> Bool {
        mode == .appleMaxProcessed && resolution == .mp12
    }

    static let hint = LiveDepthBlockReason.hardwareFormatIncompatible.message
}

/// Latest-frame-wins admission gate for the live neural depth loop: while one inference is in
/// flight every newer frame overwrites the single pending slot, so the 60 fps viewfinder never
/// queues work and always infers the freshest frame once the GPU/CoreML worker is free.
enum LatestFrameGateAction: Equatable, Sendable {
    case start(UInt64)
    case queued
}

struct LatestFrameGate: Equatable, Sendable {
    private(set) var isInFlight = false
    private(set) var pendingFrameIndex: UInt64?
    private(set) var droppedCount = 0

    mutating func offer(frameIndex: UInt64) -> LatestFrameGateAction {
        if !isInFlight {
            isInFlight = true
            return .start(frameIndex)
        }
        if let pending = pendingFrameIndex, pending != frameIndex {
            droppedCount += 1
        }
        pendingFrameIndex = frameIndex
        return .queued
    }

    /// Completes the in-flight inference and returns the newest queued frame, if any. The gate
    /// stays in-flight when a queued frame is returned so the caller starts it immediately.
    mutating func finishInference() -> UInt64? {
        if let next = pendingFrameIndex {
            pendingFrameIndex = nil
            return next
        }
        isInFlight = false
        return nil
    }

    mutating func reset() {
        isInFlight = false
        pendingFrameIndex = nil
    }
}

/// Lifecycle state for one live neural depth session: persistent `MLState` is reset on lens
/// switch / camera resume and the model is unloaded on Darkroom pause.
struct LiveDepthSessionState: Equatable, Sendable {
    private(set) var loadedModelID: String?
    private(set) var stateGeneration = 0
    private(set) var unloadCount = 0
    private(set) var resetReasons: [String] = []
    private(set) var lastEvent: String?

    var isLoaded: Bool { loadedModelID != nil }

    mutating func markLoaded(_ modelID: String) {
        loadedModelID = modelID
        stateGeneration += 1
        lastEvent = "loaded:\(modelID)"
    }

    @discardableResult
    mutating func resetTemporalState(reason: String) -> Bool {
        guard loadedModelID != nil else { return false }
        stateGeneration += 1
        resetReasons.append(reason)
        lastEvent = "reset:\(reason)"
        return true
    }

    @discardableResult
    mutating func unload(reason: String) -> Bool {
        let wasLoaded = loadedModelID != nil
        if wasLoaded {
            unloadCount += 1
            stateGeneration += 1
        }
        loadedModelID = nil
        lastEvent = "unloaded:\(reason)"
        return wasLoaded
    }
}

/// Pure telemetry formatter shared by the HUD pill and tests (`mode · FPS · ms`).
struct LiveDepthTelemetrySnapshot: Equatable, Sendable {
    var approach: LiveDepthApproach = .off
    var inferMilliseconds: Double = 0
    var fps: Double = 0
    var isPaused: Bool = false

    static let idle = LiveDepthTelemetrySnapshot()

    var pillText: String {
        let modeText = approach.shortLabel
        let fpsText = fps > 0 ? "\(Int(fps.rounded())) FPS" : "— FPS"
        let msText = inferMilliseconds > 0 ? String(format: "%.1f ms", inferMilliseconds) : "— ms"
        return "\(modeText) · \(fpsText) · \(msText)"
    }
}

/// Status badge labels for the four live-depth approach rows.
enum LiveDepthStatusBadge {
    static func label(
        for approach: LiveDepthApproach,
        isSInstalled: Bool,
        isCompactInstalled: Bool,
        hardwareDeviceAvailable: Bool,
        hardwareFormatCompatible: Bool = true
    ) -> String {
        switch approach {
        case .off:
            return "Off"
        case .depthPro2S:
            return isSInstalled ? "Installed" : "Not Installed — Download Required"
        case .compactDepthPro2S:
            return isCompactInstalled ? "Installed" : "Not Installed — Download Required"
        case .hardwareDepth:
            return (hardwareDeviceAvailable && hardwareFormatCompatible)
                ? "Hardware Ready"
                : "Lens/Format Requirement"
        }
    }
}

/// UserDefaults persistence for the Live View Depth Experiment Lab.
enum LiveDepthExperimentSettings {
    static let modeKey = "cineglass.liveDepth.mode"
    static let visualizationKey = "cineglass.liveDepth.visualization"
    static let telemetryPillKey = "cineglass.liveDepth.showTelemetryPill"
    static let compactModelURLKey = "cineglass.liveDepth.compactModelURL"

    static func loadMode(from defaults: UserDefaults = .standard) -> LiveDepthApproach {
        guard let raw = defaults.string(forKey: modeKey) else { return .off }
        return LiveDepthApproach(rawValue: raw) ?? .off
    }

    static func saveMode(_ mode: LiveDepthApproach, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: modeKey)
    }

    static func loadVisualization(from defaults: UserDefaults = .standard) -> LiveDepthVisualization {
        guard let raw = defaults.string(forKey: visualizationKey) else { return .bokeh }
        return LiveDepthVisualization(rawValue: raw) ?? .bokeh
    }

    static func saveVisualization(_ value: LiveDepthVisualization, to defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: visualizationKey)
    }

    static func loadTelemetryPill(from defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: telemetryPillKey) == nil { return true }
        return defaults.bool(forKey: telemetryPillKey)
    }

    static func saveTelemetryPill(_ enabled: Bool, to defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: telemetryPillKey)
    }

    static func loadCompactModelURL(from defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: compactModelURLKey) ?? ""
    }

    static func saveCompactModelURL(_ urlString: String, to defaults: UserDefaults = .standard) {
        defaults.set(urlString.trimmingCharacters(in: .whitespacesAndNewlines), forKey: compactModelURLKey)
    }
}
