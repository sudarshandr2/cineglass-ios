import Foundation

/// Pure geometry for the viewfinder frame guides and rangefinder brightline crop.
///
/// No SwiftUI or UIKit types are involved, so every calculation is unit-testable on any platform.
/// All rects are in the portrait viewfinder's coordinate space, origin at top-leading.
enum FrameGuideGeometry {
    /// Fallback ratio (landscape `width:height`) when a lens profile carries an unparseable guide.
    static let fallbackAspectRatio = 3.0 / 2.0

    /// Tolerance below which a digital crop factor is treated as optical (`1.0`).
    static let cropEpsilon = 1e-9

    /// Parses `"W:H"` guide strings such as `"4:3"`, `"3:2"`, `"1.85:1"`, `"2.39:1"`.
    /// Returns landscape `width / height`, or `nil` when the string is malformed or non-positive.
    static func aspectRatio(from guideString: String) -> Double? {
        let parts = guideString.split(separator: ":").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let width = Double(parts[0]),
              let height = Double(parts[1]),
              width.isFinite,
              height.isFinite,
              width > 0,
              height > 0 else {
            return nil
        }
        return width / height
    }

    /// Resolves a guide mode against the active lens's native guide string.
    static func resolvedAspectRatio(for mode: FrameGuideMode, lensNativeGuide: String) -> Double {
        if let explicitRatio = mode.aspectRatio {
            return explicitRatio
        }
        return aspectRatio(from: lensNativeGuide) ?? fallbackAspectRatio
    }

    /// Largest centered rect inside a portrait container whose portrait aspect is `1 / aspectRatio`.
    ///
    /// `aspectRatio` is the landscape `width:height` ratio (for example `2.39`). The returned rect
    /// is width-limited when the container is narrower than the guide and height-limited otherwise,
    /// and is always centered in the container.
    static func frameRect(in containerSize: CGSize, aspectRatio: Double) -> CGRect {
        let containerWidth = max(containerSize.width, 0)
        let containerHeight = max(containerSize.height, 0)
        guard containerWidth > 0,
              containerHeight > 0,
              aspectRatio.isFinite,
              aspectRatio > 0 else {
            return .zero
        }

        let portraitWidthPerHeight = 1.0 / aspectRatio
        let containerWidthPerHeight = containerWidth / containerHeight
        let frameWidth: CGFloat
        let frameHeight: CGFloat

        if containerWidthPerHeight > portraitWidthPerHeight {
            // Container is wider than the guide: limited by height.
            frameHeight = containerHeight
            frameWidth = frameHeight * portraitWidthPerHeight
        } else {
            // Container is narrower than the guide: limited by width.
            frameWidth = containerWidth
            frameHeight = frameWidth / portraitWidthPerHeight
        }

        return CGRect(
            x: (containerWidth - frameWidth) / 2,
            y: (containerHeight - frameHeight) / 2,
            width: frameWidth,
            height: frameHeight
        )
    }

    /// Convenience overload resolving the guide mode against the lens's native guide string.
    static func frameRect(in containerSize: CGSize, mode: FrameGuideMode, lensNativeGuide: String) -> CGRect {
        frameRect(
            in: containerSize,
            aspectRatio: resolvedAspectRatio(for: mode, lensNativeGuide: lensNativeGuide)
        )
    }

    /// `true` when a digital crop factor requires a rangefinder brightline crop overlay.
    static func hasRangefinderCrop(for digitalCropFactor: Double) -> Bool {
        digitalCropFactor.isFinite && digitalCropFactor > 1.0 + cropEpsilon
    }

    /// Centered rangefinder brightline crop rect inside `frameRect`.
    ///
    /// A crop factor of `1.0` (or less) returns `frameRect` unchanged; `1.5` returns a rect at
    /// `2/3` width and height; `2.0` returns a rect at half width and height.
    static func rangefinderCropRect(in frameRect: CGRect, digitalCropFactor: Double) -> CGRect {
        guard hasRangefinderCrop(for: digitalCropFactor),
              frameRect.width > 0,
              frameRect.height > 0 else {
            return frameRect
        }
        let width = frameRect.width / digitalCropFactor
        let height = frameRect.height / digitalCropFactor
        return CGRect(
            x: frameRect.midX - width / 2,
            y: frameRect.midY - height / 2,
            width: width,
            height: height
        )
    }
}
