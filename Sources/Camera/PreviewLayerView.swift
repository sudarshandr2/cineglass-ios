import AVFoundation
import QuartzCore
import UIKit

/// `UIView` backed directly by an `AVCaptureVideoPreviewLayer` for native 60 fps HDR preview.
///
/// Stage 9A.1 rotation hardening:
/// * `layerClass` is the preview layer itself, so the layer always matches the view's bounds.
/// * `layoutSubviews()` re-asserts `previewLayer.frame = bounds` inside a disabled-action
///   `CATransaction` and updates `previewLayer.connection?.videoRotationAngle` directly on the
///   main thread from the window scene's interface orientation — no fade, no implicit animation,
///   no half-black frame while rotating between Portrait and Landscape.
/// * Never touches the `AVCaptureSession` (no reconfiguration, no teardown).
final class PreviewLayerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer? {
        layer as? AVCaptureVideoPreviewLayer
    }

    /// Rotation fallback supplied by SwiftUI before the window scene is attached.
    var preferredRotationAngle: CGFloat = 90
    /// Reports a newly resolved interface angle on the main thread so `AppState` can keep the
    /// photo output connection in sync (connection-only, never session reconfiguration).
    var onRotationAngleResolved: (@MainActor (CGFloat) -> Void)?

    private var lastReportedAngle: CGFloat = 90
    /// Actor-owned capture session bound by `PreviewViewRepresentable` on creation and on every
    /// SwiftUI update. Re-asserted on window attach / layout so the preview layer can never be
    /// left detached while the session is already running.
    private var boundSession: AVCaptureSession?

    /// Binds the preview layer to the camera actor's session and immediately applies geometry
    /// + rotation. Safe to call repeatedly; a session change re-attaches the layer.
    func bind(session: AVCaptureSession) {
        boundSession = session
        guard let previewLayer else { return }
        if previewLayer.session !== session {
            previewLayer.session = session
        }
        if previewLayer.videoGravity != .resizeAspectFill {
            previewLayer.videoGravity = .resizeAspectFill
        }
        applyLayerGeometryAndRotation()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
        contentMode = .scaleAspectFill
        clipsToBounds = true
        isAccessibilityElement = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        applyLayerGeometryAndRotation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        applyLayerGeometryAndRotation()
    }

    /// Updates the fallback rotation angle and immediately re-applies geometry + rotation.
    func updatePreferredRotationAngle(_ angle: CGFloat) {
        preferredRotationAngle = CameraVideoRotation.normalizedAngle(angle)
        applyLayerGeometryAndRotation()
    }

    /// Fills `bounds` and rotates the preview connection synchronously inside a disabled-action
    /// `CATransaction` so rotation never flashes a half-black frame.
    func applyLayerGeometryAndRotation() {
        guard let previewLayer else { return }
        if let boundSession, previewLayer.session !== boundSession {
            previewLayer.session = boundSession
        }
        let angle = resolvedRotationAngle()
        let normalized = CameraVideoRotation.normalizedAngle(angle)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if previewLayer.frame != bounds {
            previewLayer.frame = bounds
        }
        if previewLayer.videoGravity != .resizeAspectFill {
            previewLayer.videoGravity = .resizeAspectFill
        }
        if let connection = previewLayer.connection,
           connection.isVideoRotationAngleSupported(normalized),
           connection.videoRotationAngle != normalized {
            connection.videoRotationAngle = normalized
        }
        CATransaction.commit()
        if normalized != lastReportedAngle {
            lastReportedAngle = normalized
            let callback = onRotationAngleResolved
            // Defer to the next MainActor turn so a layout pass never mutates SwiftUI state
            // synchronously during a view update.
            Task { @MainActor in
                callback?(normalized)
            }
        }
    }

    private func resolvedRotationAngle() -> CGFloat {
        if let orientation = window?.windowScene?.interfaceOrientation,
           let angle = Self.rotationAngle(for: orientation) {
            return angle
        }
        return preferredRotationAngle
    }

    private static func rotationAngle(for orientation: UIInterfaceOrientation) -> CGFloat? {
        switch orientation {
        case .portrait: 90
        case .portraitUpsideDown: 270
        case .landscapeLeft: 180
        case .landscapeRight: 0
        default: nil
        }
    }
}
