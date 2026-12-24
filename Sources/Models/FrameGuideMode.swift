import Foundation

/// Selectable viewfinder frame-guide ratio (PLAN.md §7).
///
/// Ratios are expressed as landscape `width:height`; the viewfinder fits them into a portrait
/// container, so a `4:3` guide renders as a `3:4`-walled portrait frame. `.lensNative` follows the
/// mounted lens profile's `aspectRatioGuide` (`4:3` for Hasselblad HC glass, `3:2` for Full Frame).
enum FrameGuideMode: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    case lensNative
    case ratio4x3
    case ratio3x2
    case ratio185
    case ratio239

    var id: String { rawValue }

    /// Landscape width ÷ height, or `nil` to follow the active lens's native guide.
    var aspectRatio: Double? {
        switch self {
        case .lensNative:
            nil
        case .ratio4x3:
            4.0 / 3.0
        case .ratio3x2:
            3.0 / 2.0
        case .ratio185:
            1.85
        case .ratio239:
            2.39
        }
    }

    /// Compact top-bar button label.
    var shortLabel: String {
        switch self {
        case .lensNative: "NATIVE"
        case .ratio4x3: "4:3"
        case .ratio3x2: "3:2"
        case .ratio185: "1.85"
        case .ratio239: "2.39"
        }
    }

    /// Full menu label.
    var menuLabel: String {
        switch self {
        case .lensNative: "Lens Native"
        case .ratio4x3: "4:3"
        case .ratio3x2: "3:2"
        case .ratio185: "1.85:1"
        case .ratio239: "2.39:1"
        }
    }

    /// Spoken description for VoiceOver.
    func accessibilityName(lensNativeGuide: String) -> String {
        switch self {
        case .lensNative:
            "Lens native, \(lensNativeGuide)"
        case .ratio4x3:
            "4 by 3"
        case .ratio3x2:
            "3 by 2"
        case .ratio185:
            "1.85 to 1 cinema"
        case .ratio239:
            "2.39 to 1 anamorphic"
        }
    }
}
