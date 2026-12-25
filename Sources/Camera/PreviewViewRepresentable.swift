import AVFoundation
import SwiftUI
import UIKit

/// Hosts the native `AVCaptureVideoPreviewLayer` and forwards tap-to-focus + pinch-to-zoom.
///
/// No per-frame Metal / Core Image processing ever touches the live preview stream: the layer
/// renders frames directly from the actor-owned `AVCaptureSession`. The only MainActor camera
/// touch points are attaching the session and applying the interface `videoRotationAngle` to the
/// preview layer's connection (so Portrait, Landscape Left, and Landscape Right previews are
/// always upright). Stage 9A.1: rotation is resolved inside `PreviewLayerView.layoutSubviews()`
/// on the main thread and reported back through `onVideoRotationAngleChanged` so the photo output
/// connection follows without ever reconfiguring or tearing down the capture session.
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
    /// Called on the main thread when the preview layer resolves a new interface rotation angle
    /// from its window scene; used only to sync the photo-output connection.
    var onVideoRotationAngleChanged: (@MainActor (CGFloat) -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        // Bind the actor-owned session unconditionally on creation (PreviewLayerView also
        // re-asserts it on window attach and every layout pass).
        view.bind(session: session)
        view.updatePreferredRotationAngle(videoRotationAngle)
        view.onRotationAngleResolved = onVideoRotationAngleChanged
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
        // Unconditional re-bind each SwiftUI update: whenever the session is running/active,
        // the preview layer is bound to it (never left showing "PREPARING OPTICS").
        uiView.bind(session: session)
        uiView.onRotationAngleResolved = onVideoRotationAngleChanged
        uiView.updatePreferredRotationAngle(videoRotationAngle)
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
