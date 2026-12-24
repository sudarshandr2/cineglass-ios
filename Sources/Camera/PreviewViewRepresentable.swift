import AVFoundation
import SwiftUI
import UIKit

/// Hosts the native `AVCaptureVideoPreviewLayer` and forwards tap-to-focus + pinch-to-zoom.
///
/// No per-frame Metal / Core Image processing ever touches the live preview stream: the layer
/// renders frames directly from the actor-owned `AVCaptureSession`.
struct PreviewViewRepresentable: UIViewRepresentable {
    let session: AVCaptureSession
    let geometry: HardwareCameraGeometry
    let currentZoomFactor: Double
    let onTapToFocus: @MainActor (CGPoint) -> Void
    let onPinchFocalLength: @MainActor (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> PreviewLayerView {
        let view = PreviewLayerView()
        view.backgroundColor = UIColor(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0, alpha: 1.0)
        if let previewLayer = view.previewLayer {
            previewLayer.videoGravity = .resizeAspectFill
            previewLayer.session = session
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
        if let previewLayer = uiView.previewLayer, previewLayer.session !== session {
            previewLayer.session = session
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
            parent.onTapToFocus(devicePoint)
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
