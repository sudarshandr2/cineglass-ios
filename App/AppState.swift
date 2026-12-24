import CoreGraphics
import Foundation
import Observation

/// MainActor coordinator for the Stage 1 camera test harness.
///
/// Owns the lens roster, Auto / Manual control state, telemetry, and last capture summary, and
/// bridges UI intent to the non-`MainActor` `CameraActor`.
@MainActor
@Observable
final class AppState {
    let lenses: [LensProfile]
    let camera: CameraActor

    var selectedLens: LensProfile?
    var controlState: CameraControlState
    var telemetry: CameraTelemetry
    var mapping: FocalMappingResult
    var geometry: HardwareCameraGeometry
    var isCameraAvailable = false
    var cameraError: CameraError?
    var isCapturing = false
    var lastCapture: CaptureSummary?
    var captureError: String?

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?

    init(camera: CameraActor = CameraActor(), bundle: Bundle = .main) {
        let loadedLenses = LensProfileLoader.loadAll(from: bundle)
        let initialLens = loadedLenses.first
        let initialControlState = initialLens.map { CameraControlState.auto(for: $0) } ?? .neutral
        let initialGeometry = HardwareCameraGeometry.iphoneProTriple
        let initialMapping = FocalLengthMapper(geometry: initialGeometry)
            .map(targetFocalLength35mm: initialControlState.targetFocalLength35mm)
        let initialTelemetry = CameraTelemetry(
            isRunning: false,
            achievedFocalMM: initialMapping.achievedHardwareFocalMM,
            zoomFactor: initialMapping.hardwareZoomFactor,
            ev100: ManualExposureController.ev100(
                iso: Double(initialControlState.iso),
                shutterSeconds: initialControlState.shutterSeconds,
                aperture: initialControlState.aperture
            ),
            iso: initialControlState.iso,
            shutterSeconds: initialControlState.shutterSeconds,
            rawAvailable: false,
            depthAvailable: false
        )

        self.camera = camera
        self.lenses = loadedLenses
        self.selectedLens = initialLens
        self.controlState = initialControlState
        self.geometry = initialGeometry
        self.mapping = initialMapping
        self.telemetry = initialTelemetry
    }

    // MARK: - Lifecycle

    /// Starts the capture session immediately (fast-first-frame) and begins telemetry polling.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        do {
            try await camera.prepareAndStart()
            isCameraAvailable = true
            cameraError = nil
            if let liveGeometry = await camera.currentGeometry() {
                geometry = liveGeometry
            }
            if let lens = selectedLens {
                mapping = FocalLengthMapper(geometry: geometry)
                    .map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
                _ = try? await camera.selectLens(lens, autoZoom: true)
            }
            await refreshTelemetry()
            startTelemetryPolling()
        } catch {
            isCameraAvailable = false
            cameraError = (error as? CameraError) ?? .cameraUnavailable
            telemetry = simulatedTelemetry()
        }
    }

    func stop() async {
        telemetryTask?.cancel()
        telemetryTask = nil
        hasStarted = false
        await camera.stop()
        isCameraAvailable = false
        telemetry = simulatedTelemetry()
    }

    // MARK: - Lens & focal length

    func selectLens(_ lens: LensProfile) {
        selectedLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)

        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.selectLens(lens, autoZoom: true)
            } catch {
                handle(error)
            }
        }
    }

    /// Two-way binding target for the manual focal slider (`13...120` mm).
    var manualFocalLength35mm: Double {
        get { controlState.targetFocalLength35mm }
        set { setManualFocalLength(newValue) }
    }

    func setManualFocalLength(_ focalLength35mm: Double) {
        let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength35mm)
        controlState.isFocalLengthManual = true
        controlState.targetFocalLength35mm = clamped
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clamped)

        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setManualFocalLength(clamped)
            } catch {
                handle(error)
            }
        }
    }

    func resetAutoFocal() {
        guard let lens = selectedLens else { return }
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)

        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.selectLens(lens, autoZoom: true)
            } catch {
                handle(error)
            }
        }
    }

    // MARK: - Focus & capture

    func focus(at devicePoint: CGPoint) {
        guard isCameraAvailable else { return }
        Task {
            do {
                telemetry = try await camera.setFocusPoint(devicePoint)
            } catch {
                handle(error)
            }
        }
    }

    func capture() {
        guard !isCapturing else { return }
        guard isCameraAvailable else {
            captureError = "Simulator · no physical camera to capture from."
            return
        }
        isCapturing = true
        captureError = nil
        Task {
            defer { isCapturing = false }
            do {
                let payload = try await camera.capturePhoto(state: controlState)
                lastCapture = CaptureSummary(payload: payload)
                await refreshTelemetry()
            } catch {
                captureError = (error as? CameraError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    // MARK: - Telemetry

    func refreshTelemetry() async {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        telemetry = await camera.telemetrySnapshot()
    }

    private func startTelemetryPolling() {
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await self?.refreshTelemetry()
            }
        }
    }

    private func simulatedTelemetry() -> CameraTelemetry {
        CameraTelemetry(
            isRunning: false,
            achievedFocalMM: mapping.achievedHardwareFocalMM,
            zoomFactor: mapping.hardwareZoomFactor,
            ev100: ManualExposureController.ev100(
                iso: Double(controlState.iso),
                shutterSeconds: controlState.shutterSeconds,
                aperture: controlState.aperture
            ),
            iso: controlState.iso,
            shutterSeconds: controlState.shutterSeconds,
            rawAvailable: false,
            depthAvailable: false
        )
    }

    private func handle(_ error: Error) {
        if let typedError = error as? CameraError {
            cameraError = typedError
        } else {
            cameraError = .configurationFailed(error.localizedDescription)
        }
    }
}
