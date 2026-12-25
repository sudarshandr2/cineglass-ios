import AVFoundation
import SwiftUI
import UIKit

/// Hosts the native `AVCaptureVideoPreviewLayer` and forwards tap-to-focus + pinch-to-zoom.
///
/// No per-frame Metal / Core Image processing ever touches the live preview stream: the layer
/// renders frames directly from the actor-owned `AVCaptureSession`. The only MainActor camera
/// touch point is attaching the session and applying the interface `videoRotationAngle` to the
/// preview layer's connection (so Portrait, Landscape Left, and Landscape Right previews are
/// always upright).
struct PreviewViewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    let geometry: HardwareCameraGeometry
    let currentZoomFactor: Double
    /// Rotation angle in degrees (`0` / `90` / `180` / `270`) matching the interface orientation.
    var videoRotationAngle: CGFloat = 90
    let onTapToFocus: @MainActor (CGPoint) -> Void
    let onPinchFocalLength: @MainActor (Double) -> Void
    /// Optional richer tap callback receiving both the normalized device point and the tap
    /// location in the preview view's coordinate space (used to place the focus reticle).
    /// The memberwise initializer keeps its existing signature; callers that omit this get the
    /// Stage 1 `onTapToFocus` behavior.
    var onTapToFocusAtPoint: (@MainActor (_ devicePoint: CGPoint, _ viewPoint: CGPoint) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.backgroundColor = UIColor(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
        if let previewLayer = view.previewLayer {
            previewLayer.videoGravity = .resizeAspectFill
            previewLayer.session = session
            Self.applyRotation(videoRotationAngle, to: previewLayer)
        }
        let tapRecognizer = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleTap(_:))
        )
        let pinchRecognizer = UIPinchGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePinch(_:))
        )
        view.addGestureRecognizer(tapRecognizer)
        view.addGestureRecognizer(pinchRecognizer)
        return view
    }

    func updateUIView(_ uiView: PreviewLayerView, context: Context) {
        context.coordinator.parent = self
        if let previewLayer = uiView.previewLayer {
            if previewLayer.session !== session {
                previewLayer.session = session
            }
            Self.applyRotation(videoRotationAngle, to: previewLayer)
        }
    }

    /// Applies the rotation to the preview layer's connection only (never touches the session or
    /// any capture device). Skips unsupported angles so UIKit can never raise an exception.
    @MainActor
    private static func applyRotation(_ angle: CGFloat, to previewLayer: AVCaptureVideoPreviewLayer) {
        guard let connection = previewLayer.connection else { return }
        let normalized = CameraVideoRotation.normalizedAngle(angle)
        guard connection.isVideoRotationAngleSupported(normalized) else { return }
        if connection.videoRotationAngle != normalized {
            connection.videoRotationAngle = normalized
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PreviewViewRepresentable
        private var pinchStartZoomFactor: Double?

        init(_ parent: PreviewViewRepresentable) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? PreviewLayerView, let previewLayer = view.previewLayer else { return }
            let layerPoint = gesture.location(in: view)
            let devicePoint = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPoint)
            if let onTapToFocusAtPoint = parent.onTapToFocusAtPoint {
                onTapToFocusAtPoint(devicePoint, layerPoint)
            } else {
                parent.onTapToFocus(devicePoint)
            }
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStartZoomFactor = parent.currentZoomFactor
            case .changed:
                guard let startZoom = pinchStartZoomFactor, gesture.scale > 0 else { return }
                let zoomFactor = startZoom * Double(gesture.scale)
                let focalLength = FocalLengthMapper.focalLength35mm(forZoomFactor: zoomFactor, geometry: parent.geometry)
                let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength)
                parent.onPinchFocalLength(clamped)
            default:
                pinchStartZoomFactor = nil
            }
        }
    }
}
