import MetalKit
import SwiftUI
import UIKit

/// Stage 9B 60 fps frame-driven Metal live viewfinder (`MTKView`, zero-copy YCbCr textures).
///
/// Replaces `AVCaptureVideoPreviewLayer` for the in-engine live look: the `MTKView` is paused
/// (`isPaused = true`, `enableSetNeedsDisplay = true`) and redrawn only when `LiveFrameBroker`
/// yields a new `LiveFrameTextures` frame, so the GPU draws at camera cadence and idles otherwise.
/// Tap-to-focus maps view coordinates through the active rotation + aspect crop to the raw sensor
/// focus point; pinch adjusts the manual 35mm-equivalent focal length.
struct LiveMetalViewfinderView: UIViewRepresentable {
    let broker: LiveFrameBroker
    let configuration: LivePreviewConfiguration
    let rotationSteps: Int
    /// Raw landscape sensor aspect ratio (4:3 on iPhone) for crop-aware tap-to-focus mapping.
    var sensorLandscapeAspectRatio: Double = 4.0 / 3.0
    let currentFocalLength35mm: Double
    let onTapToFocusAtPoint: @MainActor (LiveTapFocusMapping, CGPoint, Float?) -> Void
    let onPinchFocalLength: @MainActor (Double) -> Void
    var onRotationAngleResolved: (@MainActor (CGFloat) -> Void)? = nil
    /// Increments on every successful camera session start / foreground resume so the renderer
    /// re-arms its first-drawable-presented deferred-start callback.
    var previewSessionGeneration: Int = 0
    /// Fires once per session start after the first Metal drawable presents.
    var onFirstFramePresented: (@MainActor () -> Void)? = nil
    /// Live View Depth Experiment Lab coordinator (depth texture + bokeh/heatmap mode).
    var liveDepth: LiveDepthCoordinator? = nil

    /// `true` when Metal is available (every iPhone; also the iOS Simulator host GPU).
    static var isSupported: Bool {
        MTLCreateSystemDefaultDevice() != nil
    }

    /// Landscape-normalized sensor aspect (`width >= height`), so a Portrait 90° swap can never
    /// invert the tap-to-focus crop math.
    var resolvedSensorLandscapeAspectRatio: Double {
        let ratio = sensorLandscapeAspectRatio
        guard ratio.isFinite, ratio > 0.05 else { return 4.0 / 3.0 }
        return ratio >= 1.0 ? ratio : 1.0 / ratio
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.autoResizeDrawable = true
        view.isOpaque = true
        view.backgroundColor = UIColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1.0)
        view.clearColor = MTLClearColor(red: 0.035, green: 0.035, blue: 0.043, alpha: 1.0)
        view.isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)
        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePinch(_:)))
        view.addGestureRecognizer(pinch)

        context.coordinator.configure(view: view, broker: broker)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.update(parent: self, view: uiView)
    }

    static func dismantleUIView(_ uiView: MTKView, coordinator: Coordinator) {
        coordinator.stop()
        uiView.delegate = nil
    }

    /// MainActor-confined coordinator + `MTKViewDelegate` bridge.
    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var parent: LiveMetalViewfinderView
        private var renderer: LivePreviewRenderer?
        private weak var view: MTKView?
        private var frameTask: Task<Void, Never>?
        private var pinchStartFocalLength: Double?
        private var lastReportedAngle: CGFloat = 0
        private var didReportRotation = false
        private var lutRequest: LivePreviewLUTRequest?
        private var lutTask: Task<Void, Never>?
        var lastPresentedGeneration: Int = -1
        private var frameGeneration = 0

        init(parent: LiveMetalViewfinderView) {
            self.parent = parent
        }

        func configure(view: MTKView, broker: LiveFrameBroker) {
            self.view = view
            if renderer == nil {
                renderer = try? LivePreviewRenderer()
            }
            renderer?.update(configuration: parent.configuration)
            syncPresentedCallback()
            refreshFilmLUT(for: parent.configuration)
            view.delegate = self
            startFrameTaskIfNeeded()
            resolveRotationIfNeeded(for: view)
        }

        func update(parent: LiveMetalViewfinderView, view: MTKView) {
            self.parent = parent
            self.view = view
            renderer?.update(configuration: parent.configuration)
            renderer?.updateLiveFocusDistance(parent.configuration.liveDepthFocusDistanceMeters)
            parent.liveDepth?.updateOpticalContext(focalLength35mm: Double(parent.configuration.liveDepthFocalLengthMm))
            syncPresentedCallback()
            refreshFilmLUT(for: parent.configuration)
            if view.delegate == nil {
                view.delegate = self
            }
            // `CameraActor.stop()` finishes the broker streams (background stop, Darkroom
            // presentation) — re-open the frame stream once the session has restarted.
            startFrameTaskIfNeeded()
            resolveRotationIfNeeded(for: view)
        }

        /// Opens the broker frame stream when it is not currently being consumed. The loop exits
        /// when `LiveFrameBroker.finishStreams()` ends the stream (camera stopped) and is restarted
        /// on the next `update` after the capture session resumes.
        private func startFrameTaskIfNeeded() {
            guard frameTask == nil else { return }
            frameGeneration &+= 1
            let generation = frameGeneration
            frameTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let broker = self.parent.broker
                for await frame in broker.frames() {
                    guard !Task.isCancelled else { break }
                    self.renderer?.update(frame: frame)
                    self.view?.draw()
                }
                if self.frameGeneration == generation {
                    self.frameTask = nil
                }
            }
        }

        /// Wires the renderer's first-drawable-presented callback and re-arms it whenever a new
        /// camera session start / foreground resume bumps `previewSessionGeneration`.
        private func syncPresentedCallback() {
            guard let renderer else { return }
            renderer.onFirstFramePresented = { [weak self] in
                self?.parent.onFirstFramePresented?()
            }
            if parent.previewSessionGeneration != lastPresentedGeneration {
                lastPresentedGeneration = parent.previewSessionGeneration
                renderer.resetPresentedGate()
            }
        }

        func stop() {
            frameGeneration &+= 1
            frameTask?.cancel()
            frameTask = nil
            lutTask?.cancel()
            lutTask = nil
            lutRequest = nil
            renderer = nil
        }

        /// Re-bakes the 33³ live LUT asynchronously whenever the active stock, film engine or Film
        /// Lab look changes. Standard V2 keeps the existing CPU baker untouched; Spectral V3/V4
        /// reuse the Stage 11A GPU point-kernel baker with a bounded LRU texture cache so
        /// scrubbing across the Film drawer is instant without RAM growth.
        private func refreshFilmLUT(for configuration: LivePreviewConfiguration) {
            guard let stock = configuration.filmStock else { return }
            if configuration.usesSpectralLUT {
                refreshSpectralLUT(for: configuration, stock: stock)
            } else {
                refreshFilmV2LUT(for: configuration, stock: stock)
            }
        }

        private func refreshFilmV2LUT(
            for configuration: LivePreviewConfiguration,
            stock: FilmStockProfile
        ) {
            let key = LiveFilmLUTKey(
                stock: stock,
                overrides: configuration.filmOverrides,
                dimension: LiveFilmLUTData.defaultDimension
            )
            let request = LivePreviewLUTRequest.filmV2(key)
            guard request != lutRequest else { return }
            lutRequest = request
            lutTask?.cancel()
            let overrides = configuration.filmOverrides
            lutTask = Task { @MainActor [weak self] in
                let data = await LiveFilmLUTBaker.shared.bake(stock: stock, overrides: overrides)
                guard !Task.isCancelled, let self else { return }
                guard let device = self.view?.device ?? MTLCreateSystemDefaultDevice() else { return }
                guard let texture = LiveFilmLUTTextureFactory.makeTexture(device: device, data: data) else { return }
                self.renderer?.updateFilmLUT(texture)
                self.view?.draw()
            }
        }

        private func refreshSpectralLUT(
            for configuration: LivePreviewConfiguration,
            stock: FilmStockProfile
        ) {
            let key = LiveSpectralLUTKey(
                stock: stock,
                engine: configuration.filmEngine,
                overrides: configuration.filmOverrides,
                dimension: LiveSpectralLUTData.defaultDimension
            )
            let request = LivePreviewLUTRequest.spectral(key)
            guard request != lutRequest else { return }
            lutRequest = request
            lutTask?.cancel()
            if let cached = LiveSpectralLUTTextureCache.shared.texture(for: key) {
                renderer?.updateFilmLUT(cached)
                view?.draw()
                return
            }
            let overrides = configuration.filmOverrides
            let engine = configuration.filmEngine
            lutTask = Task { @MainActor [weak self] in
                do {
                    let data = try await LiveSpectralLUTBaker.shared.bake(
                        stock: stock,
                        engine: engine,
                        overrides: overrides
                    )
                    guard !Task.isCancelled, let self else { return }
                    guard let device = self.view?.device ?? MTLCreateSystemDefaultDevice() else { return }
                    guard let texture = LiveFilmLUTTextureFactory.makeTexture(device: device, data: data) else { return }
                    LiveSpectralLUTTextureCache.shared.store(texture, for: key)
                    self.renderer?.updateFilmLUT(texture)
                    self.view?.draw()
                } catch {
                    AppSessionLogger.shared.log(
                        .camera,
                        level: .warning,
                        "live:spectral-lut-failed stock=\(stock.id) engine=\(engine.rawValue) \(error.localizedDescription)"
                    )
                }
            }
        }

        // MARK: MTKViewDelegate (always invoked by MetalKit on the main thread)

        nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            // The drawable follows the view bounds automatically (`autoResizeDrawable`).
        }

        nonisolated func draw(in view: MTKView) {
            MainActor.assumeIsolated {
                resolveRotationIfNeeded(for: view)
                guard let renderer = self.renderer else { return }
                if let liveDepth = self.parent.liveDepth {
                    let snapshot = liveDepth.renderSnapshot()
                    renderer.updateLiveDepth(
                        texture: snapshot.texture,
                        isEnabled: snapshot.isEnabled && parent.configuration.lensActive,
                        visualization: snapshot.visualization
                    )
                } else {
                    renderer.updateLiveDepth(texture: nil, isEnabled: false, visualization: .bokeh)
                }
                _ = renderer.render(into: view)
            }
        }

        // MARK: Gestures

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? MTKView, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let location = gesture.location(in: view)
            // The renderer's viewport is the drawable (pixels) and the frame textures are the raw
            // sensor pixel dimensions, so the tap is inverted through the exact same centered
            // pipeline the fragment shader runs (`LivePreviewUniforms.tapFocusMapping`):
            // centered aspect-fit -> centered focal/aspect crop -> centered orientation rotation,
            // yielding both the AVFoundation device point and the live depth UV.
            let drawable = view.drawableSize.width > 0 && view.drawableSize.height > 0
                ? view.drawableSize
                : CGSize(width: view.bounds.width * view.contentScaleFactor, height: view.bounds.height * view.contentScaleFactor)
            // Only the landscape sensor aspect enters the transform (`normalizedSensorSize` keeps
            // width >= height), so the frame's live aspect is sufficient.
            let sensorAspect = parent.broker.latestFrameLandscapeAspectRatio ?? parent.resolvedSensorLandscapeAspectRatio
            let sensorWidth = 4000
            let sensorHeight = max(Int((Double(sensorWidth) / max(sensorAspect, 0.05)).rounded()), 1)
            guard let mapping = LivePreviewUniforms.tapFocusMapping(
                forViewPoint: location,
                viewSize: view.bounds.size,
                configuration: parent.configuration,
                drawableWidth: max(Int(drawable.width.rounded()), 1),
                drawableHeight: max(Int(drawable.height.rounded()), 1),
                sensorWidth: sensorWidth,
                sensorHeight: sensorHeight
            ) else { return }
            // Sample the active live depth texture at the exact mapped preview UV and shift the
            // live bokeh focus plane immediately before the hardware AF round-trip completes.
            let liveDepthMeters = parent.liveDepth?.sampleDepthMeters(atNormalizedSensorPoint: mapping.depthNormalizedPoint)
            if let liveDepthMeters {
                renderer?.updateLiveFocusDistance(liveDepthMeters)
            }
            parent.onTapToFocusAtPoint(mapping, location, liveDepthMeters)
        }

        @objc func handlePinch(_ gesture: UIPinchGestureRecognizer) {
            switch gesture.state {
            case .began:
                pinchStartFocalLength = parent.currentFocalLength35mm
            case .changed:
                let start = pinchStartFocalLength ?? parent.currentFocalLength35mm
                let proposed = start * Double(gesture.scale)
                parent.onPinchFocalLength(FocalLengthMapper.clampFocalLength35mm(proposed))
            case .ended, .cancelled, .failed:
                pinchStartFocalLength = nil
            default:
                break
            }
        }

        /// Resolves the window scene orientation once and reports the matching photo-output angle.
        private func resolveRotationIfNeeded(for view: MTKView) {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            let scene = scenes.first(where: { $0.activationState == .foregroundActive })
                ?? view.window?.windowScene
                ?? scenes.first
            guard let scene else { return }
            let orientation: CameraInterfaceOrientation
            switch scene.interfaceOrientation {
            case .portrait: orientation = .portrait
            case .portraitUpsideDown: orientation = .portraitUpsideDown
            case .landscapeLeft: orientation = .landscapeLeft
            case .landscapeRight: orientation = .landscapeRight
            default: orientation = .unknown
            }
            let angle = CameraVideoRotation.rotationAngle(for: orientation)
            guard !didReportRotation || abs(angle - lastReportedAngle) > 0.5 else { return }
            didReportRotation = true
            lastReportedAngle = angle
            parent.onRotationAngleResolved?(angle)
        }
    }
}
