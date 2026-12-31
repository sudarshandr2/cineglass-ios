import Foundation

/// Persisted Developer HUD preference (`UserDefaults`, default `false`).
///
/// When disabled (the default) the Viewfinder hides every engineering telemetry badge so the
/// optical frame stays completely clean. When enabled, a compact monospace telemetry tag appears
/// in the viewfinder corner.
enum DeveloperHUDSetting {
    static let defaultsKey = "cineglass.developerHUD.enabled"

    /// Reads `developerHUDEnabled`, defaulting to `false` when the key has never been written.
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return false }
        return defaults.bool(forKey: defaultsKey)
    }

    /// Persists `developerHUDEnabled`.
    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }
}
