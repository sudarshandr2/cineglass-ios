import Foundation

/// Remembers the last active Live Depth engine so the Viewfinder's quick depth toggle can switch
/// cleanly between `Off` and the user's selected engine without adding a second mode store.
///
/// `LiveDepthExperimentSettings.mode` persists `.off` when depth is switched off, so this separate
/// preference keeps the last non-off approach (defaults to the canonical AI Depth engine).
enum LiveDepthQuickPreference {
    static let defaultsKey = "cineglass.liveDepth.lastActiveEngine"

    /// Last active engine, defaulting to `.depthPro2S` when none has been recorded yet.
    static func load(from defaults: UserDefaults = .standard) -> LiveDepthApproach {
        guard let raw = defaults.string(forKey: defaultsKey),
              let approach = LiveDepthApproach(rawValue: raw),
              approach != .off else {
            return .depthPro2S
        }
        return approach
    }

    /// Records a non-off engine; `.off` is ignored so the toggle always has an engine to return to.
    static func save(_ approach: LiveDepthApproach, to defaults: UserDefaults = .standard) {
        guard approach != .off else { return }
        defaults.set(approach.rawValue, forKey: defaultsKey)
    }
}
