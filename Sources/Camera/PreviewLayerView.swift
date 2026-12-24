import AVFoundation
import UIKit

/// `UIView` backed directly by an `AVCaptureVideoPreviewLayer` for native 60 fps HDR preview.
final class PreviewLayerView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer? {
        layer as? AVCaptureVideoPreviewLayer
    }
}
