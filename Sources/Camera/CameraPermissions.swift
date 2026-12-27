import AVFoundation
import Foundation
import Observation
import Photos

/// Pure permission-gate stage shared by `CameraPermissionGate` / `PermissionGateView`.
enum CameraPermissionStage: Equatable, Sendable {
    case requesting
    case ready
    case cameraDenied
    case cameraRestricted
}

/// Stage 9C upfront permission state machine.
///
/// On launch CineGlass resolves **Camera** (`AVCaptureDevice.authorizationStatus(for: .video)`)
/// first and then **Photos Read/Write** (`PHPhotoLibrary.authorizationStatus(for: .readWrite)`)
/// before the live viewfinder starts, so the first shutter press can never be interrupted by a
/// mid-save Photos permission popup. A `.notDetermined` camera or photos status — or a
/// denied/restricted camera — surfaces the minimal `PermissionGateView` (with a Settings link
/// for a denied camera).
@MainActor
@Observable
final class CameraPermissionGate {
    private(set) var stage: CameraPermissionStage
    private(set) var cameraStatusLabel: String
    private(set) var photosStatusLabel: String
    /// Human-readable prompt for the permission currently being requested.
    private(set) var currentRequestLabel: String?

    @ObservationIgnored private var hasAttemptedRequest = false
    @ObservationIgnored private var isResolving = false

    var isReady: Bool { stage == .ready }
    var showsSettingsLink: Bool { stage == .cameraDenied || stage == .cameraRestricted }

    init() {
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addOnly = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        self.cameraStatusLabel = Self.cameraLabel(camera)
        self.photosStatusLabel = Self.photosLabel(photos)
        let resolved = Self.resolvedStage(camera: camera, photos: photos, addOnly: addOnly)
        self.stage = resolved
        self.currentRequestLabel = resolved == .requesting
            ? "Preparing Camera & Photos access…"
            : nil
    }

    // MARK: - Pure resolvers (unit-testable on Simulator)

    /// `true` when launch must present the gate before entering the live viewfinder:
    /// either Camera or Photos Read/Write is `.notDetermined`, or Camera is denied/restricted.
    nonisolated static func requiresUpfrontGate(
        camera: AVAuthorizationStatus,
        photos: PHAuthorizationStatus,
        addOnly: PHAuthorizationStatus = .authorized
    ) -> Bool {
        if camera == .notDetermined || photos == .notDetermined || addOnly == .notDetermined {
            return true
        }
        if camera == .denied || camera == .restricted { return true }
        return false
    }

    nonisolated static func resolvedStage(
        camera: AVAuthorizationStatus,
        photos: PHAuthorizationStatus,
        addOnly: PHAuthorizationStatus = .authorized
    ) -> CameraPermissionStage {
        switch camera {
        case .authorized:
            return (photos == .notDetermined || addOnly == .notDetermined) ? .requesting : .ready
        case .notDetermined:
            return .requesting
        case .denied:
            return .cameraDenied
        case .restricted:
            return .cameraRestricted
        @unknown default:
            return .cameraDenied
        }
    }

    nonisolated static func cameraLabel(_ status: AVAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .restricted: "restricted"
        @unknown default: "unknown"
        }
    }

    nonisolated static func photosLabel(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: "authorized"
        case .limited: "limited"
        case .notDetermined: "notDetermined"
        case .denied: "denied"
        case .restricted: "restricted"
        @unknown default: "unknown"
        }
    }

    // MARK: - Launch flow

    /// Resolves any pending permissions before the live viewfinder starts. Already-authorized
    /// launches pass straight through (no gate flash) and still log the clean ready state.
    func prepareOnLaunch() async {
        guard !isResolving else { return }
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addOnly = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        cameraStatusLabel = Self.cameraLabel(camera)
        photosStatusLabel = Self.photosLabel(photos)
        guard Self.requiresUpfrontGate(camera: camera, photos: photos, addOnly: addOnly) else {
            stage = .ready
            currentRequestLabel = nil
            logPermissionsReady()
            return
        }
        guard !hasAttemptedRequest else { return }
        hasAttemptedRequest = true
        isResolving = true
        defer { isResolving = false }
        await requestMissingPermissions()
    }

    /// Re-checks after returning from Settings or tapping "Check Again".
    func refreshAfterSettings() async {
        guard !isResolving else { return }
        let camera = AVCaptureDevice.authorizationStatus(for: .video)
        let photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addOnly = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        cameraStatusLabel = Self.cameraLabel(camera)
        photosStatusLabel = Self.photosLabel(photos)
        isResolving = true
        defer { isResolving = false }
        if Self.requiresUpfrontGate(camera: camera, photos: photos, addOnly: addOnly) {
            await requestMissingPermissions()
        } else {
            stage = .ready
            currentRequestLabel = nil
            logPermissionsReady()
        }
    }

    private func requestMissingPermissions() async {
        stage = .requesting
        // 1. Camera first.
        var camera = AVCaptureDevice.authorizationStatus(for: .video)
        if camera == .notDetermined {
            currentRequestLabel = "Requesting Camera access…"
            _ = await AVCaptureDevice.requestAccess(for: .video)
            camera = AVCaptureDevice.authorizationStatus(for: .video)
        }
        cameraStatusLabel = Self.cameraLabel(camera)
        guard camera == .authorized else {
            // Camera denied/restricted: surface the Settings link immediately.
            currentRequestLabel = nil
            let readWrite = PHPhotoLibrary.authorizationStatus(for: .readWrite)
            let addOnlyNow = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            stage = Self.resolvedStage(camera: camera, photos: readWrite, addOnly: addOnlyNow)
            photosStatusLabel = Self.photosLabel(readWrite)
            logPermissionsReady()
            return
        }
        // 2. Photos Read/Write immediately after Camera, before entering the live viewfinder.
        var photos = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if photos == .notDetermined {
            currentRequestLabel = "Requesting Photos access…"
            photos = await Self.requestPhotosReadWrite()
        }
        photosStatusLabel = Self.photosLabel(photos)
        // 3. Resolve add-only Photos up front too (if still undetermined after read/write) so a
        // later capture save can never be interrupted mid-save by a Photos permission popup.
        if PHPhotoLibrary.authorizationStatus(for: .addOnly) == .notDetermined {
            _ = await Self.requestPhotosAddOnly()
        }
        currentRequestLabel = nil
        let finalAddOnly = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        stage = Self.resolvedStage(camera: camera, photos: photos, addOnly: finalAddOnly)
        logPermissionsReady()
    }

    private func logPermissionsReady() {
        AppSessionLogger.shared.log(
            .camera,
            "permissions:ready camera=\(cameraStatusLabel) photos=\(photosStatusLabel)",
            flushImmediately: true
        )
    }

    private static func requestPhotosReadWrite() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
                continuation.resume(returning: status)
            }
        }
    }

    private static func requestPhotosAddOnly() async -> PHAuthorizationStatus {
        await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }
}
