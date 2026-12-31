import Foundation

/// Persisted preview-only viewfinder assists (Stage 12A). Every assist defaults to `false` so
/// the optical frame stays clean until the photographer explicitly enables it.
struct ViewfinderAssistSettings: Equatable, Sendable {
    enum Assist: String, CaseIterable, Identifiable, Sendable {
        case level
        case focusPeaking
        case zebras

        var id: String { rawValue }

        /// Compact Rams control label (`LEVEL` / `PEAK` / `ZEBRA`).
        var title: String {
            switch self {
            case .level: "LEVEL"
            case .focusPeaking: "PEAK"
            case .zebras: "ZEBRA"
            }
        }

        /// Full VoiceOver / Settings display name.
        var displayName: String {
            switch self {
            case .level: "Horizon Level"
            case .focusPeaking: "Focus Peaking"
            case .zebras: "Highlight Zebras"
            }
        }

        /// Full VoiceOver label.
        var accessibilityLabel: String { displayName }

        /// UserDefaults key (all default to `false` when absent).
        var storageKey: String { "viewfinderAssist.\(rawValue)Enabled" }
    }

    var levelEnabled = false
    var focusPeakingEnabled = false
    var zebrasEnabled = false

    /// Loads persisted assists; missing keys resolve to `false`.
    static func load(from defaults: UserDefaults = .standard) -> ViewfinderAssistSettings {
        var settings = ViewfinderAssistSettings()
        settings.levelEnabled = defaults.bool(forKey: Assist.level.storageKey)
        settings.focusPeakingEnabled = defaults.bool(forKey: Assist.focusPeaking.storageKey)
        settings.zebrasEnabled = defaults.bool(forKey: Assist.zebras.storageKey)
        return settings
    }

    /// Persists all three toggles.
    static func save(_ settings: ViewfinderAssistSettings, to defaults: UserDefaults = .standard) {
        defaults.set(settings.levelEnabled, forKey: Assist.level.storageKey)
        defaults.set(settings.focusPeakingEnabled, forKey: Assist.focusPeaking.storageKey)
        defaults.set(settings.zebrasEnabled, forKey: Assist.zebras.storageKey)
    }

    func isEnabled(_ assist: Assist) -> Bool {
        switch assist {
        case .level: levelEnabled
        case .focusPeaking: focusPeakingEnabled
        case .zebras: zebrasEnabled
        }
    }

    mutating func setEnabled(_ enabled: Bool, for assist: Assist) {
        switch assist {
        case .level: levelEnabled = enabled
        case .focusPeaking: focusPeakingEnabled = enabled
        case .zebras: zebrasEnabled = enabled
        }
    }

    mutating func toggle(_ assist: Assist) {
        setEnabled(!isEnabled(assist), for: assist)
    }
}
