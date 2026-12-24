import AVFoundation

/// Transfer box that hands the actor-owned `AVCaptureSession` reference to the preview layer.
///
/// `AVCaptureSession` is documented by Apple as safe to use from multiple threads: configuration
/// and `startRunning()` are serialized inside `CameraActor`, while `AVCaptureVideoPreviewLayer`
/// only reads the session reference on `MainActor` to render frames. The box exists solely so
/// `PreviewViewRepresentable` can attach the preview layer without exposing the actor's mutable
/// camera state.
final class PreviewSessionBox: @unchecked Sendable {
    let session: AVCaptureSession

    init(session: AVCaptureSession) {
        self.session = session
    }
}
