import CoreHaptics
import Foundation
import UIKit

/// MainActor tactile feedback service for the CineGlass viewfinder.
///
/// Plays custom `CHHapticEngine` transient patterns on devices with a Taptic Engine and falls
/// back to `UIImpactFeedbackGenerator` / `UISelectionFeedbackGenerator` on the Simulator or
/// hardware without Core Haptics. The engine restarts lazily and on scene re-activation, and its
/// reset / stop handlers hop back to the main actor before touching engine state.
@MainActor
final class HapticsEngine {
    static let shared = HapticsEngine()

    /// Distinct mechanical sensations used across the viewfinder.
    enum Cue: String, CaseIterable, Sendable {
        /// Crisp barrel click when the lens dial crosses or lands on a station.
        case lensDetent
        /// Light aperture / shutter tick while scrubbing a precision ruler.
        case manualTick
        /// Weighted mechanical snap when the shutter button is pressed.
        case shutterPress
        /// Double soft tap when a manual override resets to Auto.
        case resetAuto
    }

    private let supportsCoreHaptics: Bool
    private var engine: CHHapticEngine?
    private var isEngineRunning = false
    private var isSceneActive = true
    private var patterns: [Cue: CHHapticPattern] = [:]
    private var lastManualTickTime: TimeInterval = 0
    private var delayedFallbackTask: Task<Void, Never>?

    // UIKit fallback generators (prepared on use; no-ops on Simulator).
    private lazy var rigidGenerator = UIImpactFeedbackGenerator(style: .rigid)
    private lazy var heavyGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private lazy var softGenerator = UIImpactFeedbackGenerator(style: .soft)
    private lazy var selectionGenerator = UISelectionFeedbackGenerator()

    /// Minimum spacing between `.manualTick` cues so fast scrubs never become a haptic buzz.
    private static let manualTickMinimumInterval: TimeInterval = 0.035

    init() {
        supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    }

    // MARK: - Playback

    func play(_ cue: Cue) {
        if cue == .manualTick {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastManualTickTime >= Self.manualTickMinimumInterval else { return }
            lastManualTickTime = now
        }

        if supportsCoreHaptics, playWithCoreHaptics(cue) {
            return
        }
        playWithUIKit(cue)
    }

    // MARK: - Scene lifecycle

    /// Called from the root view's `scenePhase` changes: suspends the engine in the background
    /// and restarts it when the app becomes active again.
    func handleScenePhase(isActive: Bool) {
        isSceneActive = isActive
        if isActive {
            ensureEngineRunning()
        } else {
            isEngineRunning = false
            delayedFallbackTask?.cancel()
            engine?.stop(completionHandler: nil)
        }
    }

    /// Warms the Taptic Engine ahead of an imminent interaction (e.g. before a capture).
    func prepare() {
        if supportsCoreHaptics {
            ensureEngineRunning()
        } else {
            heavyGenerator.prepare()
            rigidGenerator.prepare()
        }
    }

    // MARK: - Core Haptics

    private func ensureEngineRunning() {
        guard supportsCoreHaptics, isSceneActive else { return }
        if engine == nil {
            do {
                let created = try CHHapticEngine()
                created.isAutoShutdownEnabled = true
                created.resetHandler = { [weak self] in
                    Task { @MainActor in
                        self?.restartAfterReset()
                    }
                }
                created.stoppedHandler = { [weak self] _ in
                    Task { @MainActor in
                        self?.isEngineRunning = false
                    }
                }
                engine = created
            } catch {
                engine = nil
                return
            }
        }
        guard let engine, !isEngineRunning else { return }
        do {
            try engine.start()
            isEngineRunning = true
        } catch {
            isEngineRunning = false
        }
    }

    private func restartAfterReset() {
        isEngineRunning = false
        ensureEngineRunning()
    }

    private func playWithCoreHaptics(_ cue: Cue) -> Bool {
        ensureEngineRunning()
        guard let engine, isEngineRunning else { return false }
        do {
            let pattern: CHHapticPattern
            if let cached = patterns[cue] {
                pattern = cached
            } else {
                let created = try Self.makePattern(for: cue)
                patterns[cue] = created
                pattern = created
            }
            let player = try engine.makePlayer(with: pattern)
            try player.start(atTime: CHHapticTimeImmediate)
            return true
        } catch {
            isEngineRunning = false
            return false
        }
    }

    private static func makePattern(for cue: Cue) throws -> CHHapticPattern {
        let events: [CHHapticEvent]
        switch cue {
        case .lensDetent:
            // Crisp barrel click: sharp primary detent with a tiny mechanical follow-up.
            events = [
                transient(at: 0, intensity: 0.80, sharpness: 0.95),
                transient(at: 0.024, intensity: 0.34, sharpness: 0.55)
            ]
        case .manualTick:
            // Light aperture / shutter tick.
            events = [
                transient(at: 0, intensity: 0.48, sharpness: 0.42)
            ]
        case .shutterPress:
            // Weighted mechanical snap: deep press followed by a crisp release click.
            events = [
                transient(at: 0, intensity: 0.95, sharpness: 0.50),
                transient(at: 0.055, intensity: 0.72, sharpness: 0.95)
            ]
        case .resetAuto:
            // Double soft tap.
            events = [
                transient(at: 0, intensity: 0.50, sharpness: 0.25),
                transient(at: 0.110, intensity: 0.42, sharpness: 0.25)
            ]
        }
        return try CHHapticPattern(events: events, parameters: [])
    }

    private static func transient(at time: TimeInterval, intensity: Float, sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(
            eventType: .hapticTransient,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness)
            ],
            relativeTime: time
        )
    }

    // MARK: - UIKit fallback

    private func playWithUIKit(_ cue: Cue) {
        switch cue {
        case .lensDetent:
            rigidGenerator.prepare()
            rigidGenerator.impactOccurred(intensity: 0.85)
        case .manualTick:
            selectionGenerator.selectionChanged()
        case .shutterPress:
            heavyGenerator.prepare()
            heavyGenerator.impactOccurred(intensity: 0.95)
            delayedFallbackTask?.cancel()
            delayedFallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(55))
                guard !Task.isCancelled else { return }
                self?.rigidGenerator.impactOccurred(intensity: 0.70)
            }
        case .resetAuto:
            softGenerator.prepare()
            softGenerator.impactOccurred(intensity: 0.50)
            delayedFallbackTask?.cancel()
            delayedFallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                self?.softGenerator.impactOccurred(intensity: 0.42)
            }
        }
    }
}
