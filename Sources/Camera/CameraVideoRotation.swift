import CoreGraphics
import Foundation

/// Maps the app's interface orientation to AVFoundation's `videoRotationAngle` for the iPhone
/// back camera, shared by the `AVCaptureVideoPreviewLayer` connection and the
/// `AVCapturePhotoOutput` connection so neither the live preview nor a saved DNG/HEIF is ever
/// sideways.
///
/// The back camera sensor is landscape-native: the preview layer needs 90° of rotation in
/// Portrait, 180° in Landscape Left (Home indicator on the left) and 0° in Landscape Right.
/// Only `0`, `90`, `180`, and `270` are valid `AVCaptureConnection` angles.
enum CameraVideoRotation {
    /// Valid `AVCaptureConnection.videoRotationAngle` values.
    static let validAngles: [CGFloat] = [0, 90, 180, 270]

    /// Rotation angle in degrees for the given interface orientation (back camera).
    static func rotationAngle(for orientation: CameraInterfaceOrientation) -> CGFloat {
        switch orientation {
        case .portrait: 90
        case .portraitUpsideDown: 270
        case .landscapeLeft: 180
        case .landscapeRight: 0
        case .unknown: 90
        }
    }

    /// Resolves an `.unknown` scene orientation from the preview's aspect ratio: a landscape
    /// preview falls back to Landscape Right (0°), everything else to Portrait (90°).
    static func resolvedOrientation(
        for previewSize: CGSize,
        reported: CameraInterfaceOrientation
    ) -> CameraInterfaceOrientation {
        guard reported == .unknown else { return reported }
        guard previewSize.width > 0, previewSize.height > 0 else { return .portrait }
        return previewSize.width > previewSize.height ? .landscapeRight : .portrait
    }

    /// Snaps an arbitrary angle to the nearest valid quarter-turn (`90` for non-finite input).
    static func normalizedAngle(_ angle: CGFloat) -> CGFloat {
        guard angle.isFinite else { return 90 }
        let wrapped = angle.truncatingRemainder(dividingBy: 360)
        let positive = wrapped < 0 ? wrapped + 360 : wrapped
        var best = validAngles[0]
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for candidate in validAngles {
            let distance = abs(candidate - positive)
            if distance < bestDistance {
                bestDistance = distance
                best = candidate
            }
        }
        return best
    }

    /// `true` when the preview aspect ratio is landscape (the Stage 8 Landscape HUD trigger).
    static func isLandscapePreview(size: CGSize) -> Bool {
        size.width > size.height && size.height > 0
    }
}
