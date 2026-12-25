# REPO_MAP.md — CineGlass Compact High-Recall Index

> **Read this first** before searching or creating any file. If a file is added, renamed, or deleted, update this map in the same commit.
> Paths are relative to `cineglass-ios/`. `(dead)` = unreachable from the app; `(test-only)` = compiled but wired only into tests. See `BLOAT_AUDIT.md` before deleting anything.
> Scope: 191 app/source Swift files, 21 test Swift files, 22 Metal/headers (20 `.metal` + 2 `.h`), 49 resource JSONs. Contracts live in `PLAN.md`; stage state in `ROADMAP.md`.

## Canonical Single Owners

| Concern | Single canonical owner | Key collaborators (same owner) | Never create |
| :--- | :--- | :--- | :--- |
| App entry / root composition | `CineGlassApp` | `CameraRootView` | a second `@main` or root coordinator |
| Viewfinder state & controls | `AppState` (`App/AppState.swift`) | `CameraControlState`, `ParameterScale`, `AutoZoomToast`, `FocusReticleState` | `CameraViewModel` / parallel viewfinder store |
| Darkroom state | `DarkroomState` (`App/DarkroomState.swift`) | `DarkroomTab`, `RenderProgressState` | `DarkroomViewModel` / second editor store |
| Session & Hardware | `CameraActor` | `CameraSessionQueue`, `CameraSessionPolicy`, `CameraTelemetry`, `CameraError`, `PreviewSessionBox` | a second session owner, `CameraManager` |
| Still capture settings | `CapturePipeline` | `PhotoCaptureDelegate` (Bayer RAW format picker lives in `CapturePipeline`; external DNG write in `DarkroomSessionStore`) | `PhotoCaptureManager` / parallel settings builder |
| Zoom / exposure / focus / WB | `ManualExposureController` | `FocalLengthMapper`, `CameraVideoRotation`, `CameraInterfaceOrientation` | a second hardware-control helper |
| Hardware lens discovery | `HardwareLensCatalog` | `HardwareFocalMatcher`, `FocalLengthMapper` | hardcoded device tables elsewhere |
| Live frames / live preview | `LiveFrameBroker` (frames) + `LivePreviewRenderer` (Metal) | `LiveMetalViewfinderView`, `LivePreviewConfiguration`, `LivePreviewUniforms`, `LiveHistogramMath`, `LiveViewfinder.metal` | a second `AVCaptureVideoDataOutput` broker |
| Depth inference & fallback | `DepthPro2CoreMLEstimator` | `DepthEstimatorProtocol`, `TiledDepthFusion`, `DepthPro2MetricMath`, `DepthPro2ModelTier`, `NativeDepthFallback`, `DepthInferenceWatchdog` | `DepthManager` / parallel Estimator |
| Model download & install | `ModelDownloader` | `ModelZipExtractor`, `HuggingFaceTreeParser` (+ Entry/File/Error), `ModelInstallerModel` | second downloader / Files installer |
| RAW Decode | `RawDemosaic` | `SceneLinearDecoder` (Chromagraph ACEScg linear), `FilmEditSidecar` | second demosaic or linear decoder |
| Film Render (Film V2) | `FilmPipeline` | `LabTimingEngine`, `LightAnalyzer`, `FilmShaderUniforms`, `FilmTexturePool` | `FilmPipelineEngine`-shaped second V2 path |
| Chromagraph film graph | `FilmPipelineEngine` | `ChromagraphExporter`, `ChromagraphFilmShaders.metal` | forking Chromagraph logic into `FilmPipeline` |
| Process Zero mode | `ProcessZeroPipeline` | `ProcessZeroMath`, `ProcessZero.metal` | another direct-develop pipeline |
| 23-stock photochemical engine | `PhotochemicalEngine` (test-only) | `PhotochemicalStages.metal`, `ScannerProfile`, `NegativeInspectionMode` | wiring a second photochemical actor |
| Optical Render (23 stages) | `OpticalPipeline` | `OpticalShaderUniforms`, `CoCAndTileEngine`, `PSFBaker`, `PatentRayTracePSFBaker`, `DistortionLUTGenerator`, `OcclusionLayerMath`, `SignedCoCMath`, `PatentCardinalMath` | second optical graph / stage owner |
| PSF atlas baking | `PSFBaker` (routes patent glass to `PatentRayTracePSFBaker`) | `PatentCardinalMath`, `PSFAtlasLayout`, `OpticalCommon.h` | parallel PSF baker |
| CoC / focus-plane math | `SignedCoCMath` + `CoCAndTileEngine` | focus-plane median reference inlined test-local in `CoCAndPSFTests` | inline duplicate CoC formulas |
| Render orchestration | `MasterRenderCoordinator` (Optical 23 → Film V2) | `MemoryBudgetMonitor`, `LinearPreviewSource`, `QueueConfinedBox` | second render coordinator |
| Storage | `DarkroomSessionStore` | `DarkroomSessionRecord`, `MetricDepthCacheCodec`, `PhotoImportInspector` | another session/RAW/depth-cache writer |
| Recipes | `PresetStore` | `CineGlassRecipe` | second recipe store |
| Photos Export | `PhotoKitSaver` | `FilmExifTag`, `CaptureMetadata` | second PhotoKit/EXIF saver |
| Lens models | `LensProfile` (+ `LensProfileLoader`) | `LensCharacterOverrides`, `OpticalPrescription`, `OpticalSurface` | duplicate lens model/loader |
| Film models | `FilmStockProfile` (+ `FilmStockLoader`) | `FilmStockMetadata`, `FilmStockOption`, `FilmStockSearchEngine` | duplicate stock model/loader |
| Design tokens / glass / layout | `ThemeTokens` + `CineGlassSurface` (`GlassModifiers`) + `ViewfinderLayoutMetrics` | `HapticsEngine`, `ViewfinderElementID`, `ViewfinderSafeInsets` | new token enums or magic paddings |
| Darkroom UI root | `DarkroomEditorView` | `DarkroomCanvasView`, `DarkroomBottomPanel`, `DarkroomTopBar`, `RenderProgressHUD` | a second Darkroom editor |
| Model installer UI | `ModelDownloadSheet` | `ModelInstallerModel`, `DepthRuntimeCard` | another installer sheet |

---

## App/ — composition & observable state (9 Swift + Info.plist + Assets)

- `App/CineGlassApp.swift` — `@main` scene → `CameraRootView`; background hook calls `DepthPro2CoreMLEstimator.shared.unloadModel()`. **Owner:** `CineGlassApp`.
- `App/AppState.swift` — `@Observable @MainActor` viewfinder state machine: session start/stop, lens/focal/aperture/exposure/focus/WB controls, autofocus/AE, capture + PhotoKit save + toast (`2157L`); loads 26-lens catalog + 23-stock catalog, binds stock by `FilmStockProfile.id`; hosts `ActionBreadcrumb` (`Application Support/last_action_breadcrumb.txt`). **Owner:** `AppState`.
- `App/DarkroomState.swift` — `@Observable @MainActor` Darkroom editor: session load/import, film-edit sidecar, preview/exports (unloads Depth Pro 2 before export, caps Chromagraph working edge), recipes, 26-lens catalog, 23-stock by-id selection, export breadcrumbs, model status (`1254L`). **Owner:** `DarkroomState`.
- `App/AutoZoomToast.swift` — auto-zoom toast value (`message`, id). **Owner:** `AppState` → `AutoZoomToastView`.
- `App/FocusReticleState.swift` — tap-to-focus reticle position/lock state. **Owner:** `AppState` → `FrameGuideOverlay`.
- `App/RenderProgressState.swift` — Full Cinema Export phase/progress model. **Owner:** `DarkroomState` → `RenderProgressHUD`.
- `App/DarkroomTab.swift` — bottom Darkroom tab enum (Lens / Film Lab / Recipes). **Owner:** `DarkroomState` → `DarkroomTabBar`.
- `App/CaptureSummary.swift` — last-capture summary (`timestamp` + `summaryText`, `82L`) surfaced as the thumbnail accessibility value; computed from payload/render at capture time. **Owner:** `AppState`.
- `App/CineGlassBootstrapInfo.swift` — Stage 0 bundle constants + live Metal/RAM/iOS telemetry (`52L`); only `CineGlassSmokeTests` reads it. **Owner:** none live (test fixture).
- `App/Info.plist` · `App/Assets.xcassets/` (`AppIcon`, `AccentColor`, `LaunchBackground`) — bundle privacy strings, icon, accent, launch color. **Owner:** `project.yml`.

## Sources/Camera/ — capture, hardware, live preview (23 Swift + 1 Metal)

- `CameraActor.swift` — serial non-MainActor owner of `AVCaptureSession`, device discovery/activation, zoom ramps, exposure/focus/WB locks, capture API (`1442L`). **Owner:** `CameraActor`.
- `CameraSessionQueue.swift` — serial queue bridged to async (`run`); `CameraSessionPolicy.swift` — preset/zoom ceiling/exact `maxPhotoDimensions` policy; `CameraTelemetry.swift` — published telemetry snapshot; `CameraError.swift` — typed errors; `PreviewSessionBox.swift` — transfer box for preview session; `CameraInterfaceOrientation.swift` — UIKit-free orientation mirror; `CameraVideoRotation.swift` — orientation → `videoRotationAngle`. **Owner:** `CameraActor`.
- `CapturePipeline.swift` — per-capture request, output capabilities, live-validated photo settings (`makeSettings` checks available(raw) formats, ProRAW/Bayer zoom+speed rules, active-format/output `maxPhotoDimensions`, clamped prioritization, codec, flash, depth), delegate attach, session recovery validation (`457L`); `PhotoCaptureDelegate.swift` — one-shot `AVCapturePhotoCaptureDelegate` extracting Sendable payloads. **Owner:** `CapturePipeline`.
- `ManualExposureController.swift` — pure EV/ISO/shutter/aperture/zoom math + device configuration helpers; `FocalLengthMapper.swift` — `HardwareCameraGeometry`, 35mm-equiv ↔ `videoZoomFactor` mapping; `HardwareLensCatalog.swift` — real device lens descriptors/capabilities/standard stops; `HardwareFocalMatcher.swift` — matches a virtual lens to physical camera + zoom (explicit `<24mm` Ultra Wide / `24–99mm` Main Wide / tele-at-native routing). **Owner:** `ManualExposureController` / `HardwareLensCatalog`.
- `PreviewViewRepresentable.swift` — SwiftUI host + tap/pinch gestures; `PreviewLayerView.swift` — `AVCaptureVideoPreviewLayer` view; used for native 60 fps preview fallback. **Owner:** `CameraActor` preview path (hosted by `CameraRootView`).
- `LiveFrameBroker.swift` — single `AVCaptureVideoDataOutput`, zero-copy CVMetalTextureCache frames + throttled histogram; `LiveHistogramMath.swift` — 64-bin histogram math; `LivePreviewRenderer.swift` — Metal live render pass; `LivePreviewConfiguration.swift` · `LivePreviewUniforms.swift` — live render config (lens character + selected stock halation/balance/contrast/saturation) + 112-byte uniform mirror + aspect-fit math; `LiveMetalViewfinderView.swift` — `MTKView` representable. **Owner:** `LiveFrameBroker` + `LivePreviewRenderer`.
- `Sources/Camera/Shaders/LiveViewfinder.metal` — live YCbCr→glass/halation/grain/histogram kernels. **Owner:** `LivePreviewRenderer`.
- `AspectCropper.swift` — working aspect-ratio options + crop geometry. **Owner:** `AspectCropper`.

## Sources/Depth/ — Depth Pro 2 & model installation (19 Swift)

- `DepthPro2CoreMLEstimator.swift` — actor: model tier load/compile, CoreML global+sequential tile inference, worker queue, watchdog, fallback, telemetry stream, unload (`1706L`). **Owner:** `DepthPro2CoreMLEstimator`.
- `DepthEstimatorProtocol.swift` — `DepthEstimatorProtocol`, `DepthEstimationInput`, `MetricDepthMap`, `DepthSource`, errors; `DepthPro2MetricMath.swift` — inverse-depth ↔ metric geometry; `TiledDepthFusion.swift` — Huber IRLS alignment, raised-cosine blend, HF contour fusion; `DepthPro2ModelTier.swift` — S/B/L tiers, resolution functions, compute backend, execution plan policy; `DepthPro2WorkerQueue.swift` — dedicated CoreML blocking queue; `DepthInferenceWatchdog.swift` — timeout wrapper; `DepthModelCrop.swift` · `DepthModelOutput.swift` — aspect-fill crop + one-pass output; `NativeDepthFallback.swift` — offline `AVDepthData`/metric-plane estimator. **Owner:** `DepthPro2CoreMLEstimator`.
- `ModelDownloader.swift` — actor: manifest/settings, download, SHA-256 stream verify, extraction, compile, install, state stream (`1151L`); `ModelZipExtractor.swift` — dependency-free stored/DEFLATE unzip; `HuggingFaceTreeParser.swift` · `HuggingFaceTreeEntry.swift` · `HuggingFaceFile.swift` · `HuggingFaceTreeError.swift` — Hugging Face tree API decode/resolve/safety. **Owner:** `ModelDownloader`.
- `DepthEngineLoadState.swift` · `DepthEngineRuntimeSnapshot.swift` · `DepthEngineSelfTestResult.swift` — installer/telemetry state values. **Owner:** `DepthPro2CoreMLEstimator` → `ModelInstallerModel`.

## Sources/Models/ — shared domain values (25 Swift)

- `LensProfile.swift` — lens profile schema + `LensProfileLoader` (6 legacy + 20 patent names); `LensCharacterOverrides.swift` — per-lens character controls; `OpticalPrescription.swift` · `OpticalSurface.swift` — patent Surface & Stop schema-2 prescription. **Owner:** `LensProfile`.
- `FilmStockProfile.swift` — Film V2 / catalog profile schema + `FilmStockLoader` (4 legacy + 19 catalog names); `FilmStockMetadata.swift` — `FilmProcessType`, `FilmStockCategory`, `OrangeMask`; `FilmStockOption.swift` — 4 launch options; `FilmStockSearchEngine.swift` — facets, weighted search, scene-context recommendations. **Owner:** `FilmStockProfile`.
- `ScannerProfile.swift` — virtual scanner curves (only `PhotochemicalEngine`/tests); `NegativeInspectionMode.swift` — negative inspection modes (only `PhotochemicalEngine`). **(test-only)**.
- `CaptureMetadata.swift` — EXIF/lens context + `CapturedFramePayload`; `DepthMapArchive.swift` — serialized native depth; `FilmExifTag.swift` — custom EXIF UserComment JSON; `CaptureProcessingMode.swift` — `PhotoDimensions` + capture mode roster. **Owner:** `CaptureMetadata` / `CaptureProcessingMode`.
- `CameraControlState.swift` — Auto/Manual camera control snapshot + reset helpers; `CameraFlashMode.swift` — flash preference; `LabTimingOverrides.swift` — manual Film Lab overrides; `FilmLabSettings.swift` — UI/persisted Film Lab mirror + effect ranges. **Owner:** `CameraControlState` / `LabTimingOverrides`.
- `RenderRequest.swift` — `RenderQualityTier`, `PipelineMode`, render request; `ParameterScale.swift` — ruler detents + formatting + scale factory; `ActiveParameterPopover.swift` — popover parameter enum; `ViewfinderPanel.swift` — presented panel enum; `FrameGuideMode.swift` · `FrameGuideGeometry.swift` — guide ratios + pure geometry; `FocusDepthSampler.swift` — bilinear inverse-depth tap sampling. **Owner:** `RenderRequest` / `ParameterScale` (viewfinder input models under `AppState`).

## Sources/OpticalEngine/ — 23-stage optical graph (10 Swift + 10 Metal + 1 header)

- `OpticalPipeline.swift` — actor: full 23-stage graph, PSOs, `MTLHeap` arena/buffer caches, stage execution, readbacks (`4084L`); `OpticalShaderUniforms.swift` — uniform/record ABI mirrors. **Owner:** `OpticalPipeline`.
- `CoCAndTileEngine.swift` — actor for Stages 6/8/9 (focus/depth, signed CoC, tile bounds); `PSFBaker.swift` — actor for Stage 7 dual-sign RGBA16Float 13×8 PSF atlases + patent dispatch; `PatentRayTracePSFBaker.swift` — actor for Surface & Stop 3D skew-ray PSF atlases; `PatentCardinalMath.swift` — thick-lens paraxial cardinal points; `DistortionLUTGenerator.swift` — actor/cache for Stage 23 LUT texture; `DistortionLUTMath.swift` — pure Brown-Conrady/mustache LUT math. **Owner:** `OpticalPipeline` (graph), `PSFBaker` (PSF), `CoCAndTileEngine` (CoC).
- `OcclusionLayerMath.swift` — histogram → layer centers/thresholds (Stage 14 CPU mirror); `SignedCoCMath.swift` — pure signed CoC px/1/40 bokeh math. **Owner:** `SignedCoCMath` (pure math).
- `Shaders/PSFBaker.metal` — Stage 7 chromatic wavefront + front/rear baffle kernel; `Shaders/CoCAndTileBounds.metal` — Stages 6/8/9; `Shaders/PullPushInpaint.metal` — Stages 10/11 pull-push + structure-tensor steering; `Shaders/SpecularExtract.metal` — Stages 12/18 sparse highlights; `Shaders/OcclusionLayers.metal` — Stages 13/14 mips + 4-layer split; `Shaders/PSFGather.metal` — Stages 15/19 448 bg / 384 fg gathers; `Shaders/BokehSplatRL.metal` — Stages 16/20 RL deconvolution + RGB splat; `Shaders/MAPDefringe.metal` — Stage 17 MAP unmix + soft alpha; `Shaders/LensFinishing.metal` — Stages 21/22/23 vignette/tint/glare/LUT warp; `Shaders/PatentRayTracePSFBaker.metal` — patent 3D skew-ray bake; `Shaders/OpticalCommon.h` — shared MSL types/helpers. **Owner:** `OpticalPipeline` (no shader edits without explicit approval).

## Sources/FilmEngine/ — photochemical film graphs (12 Swift + 8 Metal + 1 header)

- `FilmPipeline.swift` — actor: Film V2 Steps 1–15 graph, PSOs, texture recycling, linear-exposure handoff, readbacks (`1779L`); `FilmShaderUniforms.swift` — all Film V2 uniform mirrors; `LabTimingEngine.swift` — auto/manual neg EV, printer lights, curves/params; `LightAnalyzer.swift` — GPU light-reduction Swift mirror; `FilmTexturePool.swift` — actor-owned transient texture recycler. **Owner:** `FilmPipeline`.
- `RawDemosaic.swift` — RAW/HEIF/JPEG → scene-linear RGB (selector-guarded neutral `CIRAWFilter`/CPU + Metal AHD) (`515L`); `SceneLinearDecoder.swift` — actor: Chromagraph ACEScg linear negative decode + proxy cache (reuses `RawDemosaic.configureNeutralFilter`, autoreleasepool-scoped Core Image render); `FilmEditSidecar.swift` — persisted Chromagraph sidecar, `ChromagraphUniforms`, `.cube` LUT parser. **Owner:** `RawDemosaic` (decode), `SceneLinearDecoder` (Chromagraph negative).
- `FilmPipelineEngine.swift` — actor: Chromagraph film graph (Dual-Kawase halation, 3D LUT, tetrahedral interpolation, grain, P3 readback/HEIC) (`409L`); `ProcessZeroPipeline.swift` — actor: Process Zero direct-develop path; `ProcessZeroMath.swift` — CPU mirror of `ProcessZeroParams`/stats. **Owner:** `FilmPipelineEngine` (Chromagraph), `ProcessZeroPipeline` (Process Zero).
- `PhotochemicalEngine.swift` — actor: 23-stock photochemical (structural MTF, C-41 mask, scanner, E-6, B&W, negative inspection) (`409L`); only `FilmStockSearchAndCatalogTests` calls it. **(test-only / unwired from app)**.
- `Shaders/LightAnalysisReduce.metal` — Light Analysis reduction; `Shaders/CAT16AndExposure.metal` — CAT16 + virtual exposure; `Shaders/Halation.metal` — halation scatter; `Shaders/NegativeDIRGrain.metal` — negative curves, DIR couplers, grain, neg fade; `Shaders/PrintAndViewing.metal` — 2383/3513 print, print fade, viewing; `Shaders/PerceptualExport.metal` — Oklab Hunt + dye matrix/export; `Shaders/ChromagraphFilmShaders.metal` — Chromagraph graph kernels; `Shaders/ProcessZero.metal` — Process Zero kernels; `Shaders/PhotochemicalStages.metal` — photochemical kernels (test-only); `Shaders/FilmCommon.h` — shared film MSL types/helpers. **Owner:** `FilmPipeline` (V2), `FilmPipelineEngine` (Chromagraph), `ProcessZeroPipeline` (PZ).

## Sources/Pipeline/ — orchestration (5 Swift)

- `MasterRenderCoordinator.swift` — Demosaic → Optical 23 → Film V2 → export orchestration + result metrics; `MemoryBudgetMonitor.swift` — available-memory tier selection; `LinearPreviewSource.swift` — pre-demosaiced linear RGB preview carrier; `QueueConfinedBox.swift` — unchecked transfer box for queue-confined references. **Owner:** `MasterRenderCoordinator`.
- `ChromagraphExporter.swift` — actor: aspect-cropped Chromagraph film export → Display P3 HEIC/data; also hosts `AspectCropRequest`. **Owner:** `ChromagraphExporter`.

## Sources/Storage/ — persistence (7 Swift)

- `DarkroomSessionStore.swift` — actor: session directories, `raw.dng`, preview, depth cache, sidecar, import/delete/load; `DarkroomSessionRecord.swift` — session/focus metadata Codable; `MetricDepthCacheCodec.swift` — `depth.bin` binary codec; `PhotoImportInspector.swift` — imported photo dimensions/EXIF focal length. **Owner:** `DarkroomSessionStore`.
- `PhotoKitSaver.swift` — actor: Photos save + HEIC/PNG/JPEG encoding + custom EXIF/LensModel metadata + quantizers. **Owner:** `PhotoKitSaver`.
- `PresetStore.swift` — actor: recipe JSON persistence + validation; `CineGlassRecipe.swift` — saved look model. **Owner:** `PresetStore`.

## Sources/UI/Viewfinder/ — root viewfinder chrome (44 Swift)

- `CameraRootView.swift` — root viewfinder: boot/warmup, live Metal vs preview layer vs simulator, capture actions, Darkroom cover, model sheet; `CameraUnavailableView.swift` — retry/error state; `SimulatorViewfinderView.swift` — synthetic fallback scene; `ViewfinderWarmupView.swift` — fast-launch placeholder. **Owner:** `CameraRootView`.
- `ViewfinderHUD.swift` — floating HUD composition shared by portrait/landscape → `ViewfinderTopBar.swift` (top deck, badges, histogram slot), `PortraitBottomDeck.swift` (3-row thumb deck), `LandscapeBottomBar.swift` (landscape bottom bar), `LandscapeRightRail.swift` (landscape right rail), `ViewfinderPanelHost.swift` (active panel router), `StatusNoticeToastView.swift` (transient capture/camera notice), `AutoZoomToastView.swift` (auto-zoom pill). **Owner:** `ViewfinderHUD`.
- `CinemaGlassPill.swift` — lens chip; `FocalLengthCapsule.swift` — always-centered `ScrollViewReader` horizontal lens wheel over all 26 lenses (widest first, stationary center amber indicator; also defines the `HardwareFocalStopsStrip` Portrait entry alias); `FocalStopButton.swift` — centered wheel stop; `FilmLabPopover.swift`/`FilmStockPickerPopover.swift`; `CaptureThumbnailButton.swift` — last-capture thumbnail; `TelemetryCapsule.swift` + `TelemetrySegmentView.swift` — ISO/shutter/EV/WB capsule; `RAWBadgePill.swift` — RAW pill; `RailCircularPill.swift` — landscape circular parameter pill. **Owner:** `ViewfinderHUD` deck subviews (`PortraitBottomDeck` / `LandscapeBottomBar` / `LandscapeRightRail`).
- `LiveHistogramPill.swift` + `LiveHistogramWaveform.swift` — live 64-bin histogram sparkline. **Owner:** `ViewfinderTopBar` / `LiveHistogramMath`.
- `ViewfinderPanelHost.swift` panels (same owner as host, each `.id(panel.id)`): `ManualScrubberPopover.swift` — precision slider popover; `PrecisionRulerScrubber.swift` + `RulerTicksShape.swift` — tactile detent ruler; `ScrubberPopoverHeader.swift` · `ScrubberResetButton.swift` — popover chrome; `LensApertureSheet.swift` — lens roster + aperture; `OpticsDrawer.swift` — quick aperture/focal/VF drawer; `FilmLabPopover.swift` — quick film lab; `FilmStockPickerPopover.swift` — film stock picker; `GlassPanelHeader.swift` — shared panel header. **Owner:** `ViewfinderPanelHost`.
- `FrameGuideOverlay.swift` — frame guide/corner/tap-focus overlay → `CurvedCornerBracketsShape.swift` (active frame corners), `RuleOfThirdsShape.swift` (grid), `RangefinderCropOverlay.swift` + `FrameMatteShape.swift` (digital crop brightline + matte), `FocusReticleView.swift` + `FocusReticleReadoutChip.swift` (tap-to-focus reticle + distance), `OpenCenterCrosshairShape.swift` (shared open-center crosshair); `CornerBracketsShape.swift` — shared L-bracket shape (also used by `AutoFocusBracketIcon`). **Owner:** `FrameGuideOverlay`.
- `ThumbnailDecoder.swift` — actor: ImageIO downsample of HEIF/JPEG bytes for thumbnails. **Owner:** `ThumbnailDecoder`.

## Sources/UI/Darkroom/ — recreation editor (18 Swift)

- `DarkroomEditorView.swift` — root full-screen Darkroom cover: library vs canvas, import, compare, export, progress, model sheet; `DarkroomTopBar.swift` — floating close/compare/status/export chrome; `DarkroomCanvasView.swift` — tap-to-focus image canvas + compare; `DarkroomCanvasGeometry.swift` — pure canvas layout math; `CompareSplitView.swift` — draggable before/after curtain; `FocusTargetReticle.swift` — retroactive tap-focus reticle; `RenderProgressHUD.swift` — export progress; `DarkroomBannerView.swift` — shared inline notice; `DarkroomLibraryView.swift` · `DarkroomSessionRow.swift` — saved-session browser + row. **Owner:** `DarkroomEditorView`.
- `DarkroomBottomPanel.swift` — bottom dock switching tabs; `DarkroomTabBar.swift` — 3-way Lens/Film Lab/Recipes control; `LensEditorPanel.swift` — all 26 lenses grouped by focal length (scrollable) + aperture/pipeline controls; `FilmLabSheet.swift` — 23-stock catalog + timing/effects; `PrinterLightsEditor.swift` — R/G/B printer lights editor; `RecipesPanel.swift` — saved recipes list/save/apply/delete; `DarkroomToggleRow.swift` — labeled switch row; `DarkroomActionButton.swift` — shared capsule action button. **Owner:** `DarkroomBottomPanel`.

## Sources/UI/DesignSystem/ — tokens, glass, icons, layout (16 Swift)

- `ThemeTokens.swift` — Obsidian/amber/white tokens, spacing, radii, typography/mono helpers; `GlassModifiers.swift` — `CineGlassSurface` refractive glass + view modifiers; `CineGlassPressStyle.swift` — press feedback button style; `AmberActiveRingModifier.swift` — `.amberActiveRing` glow + Differentiate Without Color ring; `HapticsEngine.swift` — MainActor haptic service; `GlassCircleButton.swift` — circular glass icon button. **Owner:** `ThemeTokens` + `GlassModifiers` + `HapticsEngine`.
- `CinemaShutterButton.swift` + `CinemaShutterButtonStyle.swift` — crimson 72 pt shutter + press spring (wraps `CaptureProgressRing` from `UI/Viewfinder/CaptureProgressRing.swift`). **Owner:** `CinemaShutterButton`.
- `AutoFocusBracketIcon.swift` — AF/MF bracket glyph; `FilmCanisterIcon.swift` · `FilmReelIcon.swift` — vector film icons. **Owner:** `ThemeTokens` icon set.
- `ViewfinderLayoutMetrics.swift` — pure portrait/landscape framed layout rectangles + sizes (`592L`); `ViewfinderElementID.swift` — element identity enum; `ViewfinderOrientation.swift` — chrome orientation enum; `ViewfinderPlacement.swift` — `.viewfinderPlacement(rect)` positioning helper; `ViewfinderSafeInsets.swift` — UIKit-free safe insets. **Owner:** `ViewfinderLayoutMetrics`.

## Sources/UI/Onboarding/ — model installer (3 Swift)

- `ModelDownloadSheet.swift` — installer sheet: tier/resolution choices, Hugging Face one-tap install, Files import, self-test, incomplete crash-breadcrumb banner from `ActionBreadcrumb`; `ModelInstallerModel.swift` — `@Observable @MainActor` installer state/controller; `DepthRuntimeCard.swift` — live runtime telemetry/control card. **Owner:** `ModelDownloadSheet` + `ModelInstallerModel`.

## Resources/ — bundled JSON & assets (every profile name below is `<name>.json`; `.gitkeep` placeholders exist in empty source/resource dirs)

- `Resources/LensProfiles/` — 6 calibrated legacy profiles: `hc_50_f35`, `hc_80_f28`, `hc_150_f32`, `leica_q_28_f17`, `leica_q3_43_f2`, `batis_85_f18`; `patent/` — 20 Surface & Stop profiles: `laowa_12_f28_zerod`, `zeiss_biogon_21_f45`, `leica_summilux_28_f17_patent`, `nikon_afs_28_f14e`, `nikon_w_nikkor_35_f18`, `zeiss_biogon_35_f28`, `voigtlander_nokton_35_f12`, `fujinon_gw690_90_f35`, `schneider_supersymmar_110_f56`, `leica_elcan_50_f2`, `zeiss_planar_50_f14`, `nikon_nikkor_50_f14`, `canon_rf_50_f12l`, `nikon_z_58_f095_noct`, `nikon_af_85_f14d`, `fujinon_85_f4_sf`, `cooke_100_f15`, `canon_rf_100_f28l_macro`, `canon_rf_135_f18l`, `vivitar_s1_200_f3`. **Owner:** `LensProfileLoader` (roster in `profileFileNames` / `patentProfileFileNames`).
- `Resources/FilmStocks/` — 4 legacy: `vision3_500t_2383`, `vision3_250d_2383`, `vision3_500t_3513`, `archival_faded_print`; `catalog/` — 19: `kodak_portra_160`, `kodak_portra_400`, `kodak_portra_800`, `kodak_gold_200`, `kodak_ultramax_400`, `kodak_ektar_100`, `kodak_vision3_50d_2383`, `cinestill_400d`, `cinestill_800t`, `fuji_classic_chrome`, `fuji_classic_neg`, `fuji_provia_100f`, `fuji_velvia_50`, `fuji_astia_soft`, `fuji_pro_400h`, `fuji_reala_ace`, `kodak_trix_400`, `fuji_acros_100`, `ilford_hp5_400`. **Owner:** `FilmStockLoader` (roster in `profileFileNames` / `additionalProfileFileNames`).

## Tests/ — verification (21 Swift + PythonReference)

- Swift (`Tests/CineGlassTests/`): `CineGlassSmokeTests` (bootstrap/telemetry); `CameraRecoveryTests` (session policy/recovery); `LiveViewfinderAndAspectTests` + `ViewfinderGeometryTests` + `ViewfinderLayoutBoundsTests` (live preview/histogram, geometry, layout bounds, HF parser); `FocalLengthMapperTests` + `ManualExposureMathTests` + `HardwareFocalMatcherTests` + `HardwareLensCatalogTests` (hardware/focal/EV math); `LensProfileDecodingTests` + `FilmStockSearchAndCatalogTests` (26 lens / 23 stock decode+search, real-Metal 5-stock distinctness) + `ViewfinderFOVTransformTests` (4:3 1.0× FOV, portrait swap, `<24mm` Ultra-Wide routing, export encoding/EXIF/PhotoKit assembly); `DepthPro2TierTests` + `DepthTilingMathTests` + `CoCAndPSFTests` (incl. test-local `FocusPlaneReference`) + `OpticalPipeline23Tests` + `PatentRayTraceOpticalTests` (depth, fusion, PSF/CoC, 23-stage optical, patent ray trace); `FilmV2ColorMathTests` + `ChromagraphPipelineTests` + `RenderPipelineSanityTests` (film V2, Chromagraph, end-to-end sanity); `DarkroomSessionTests` (store/cache/sidecar/recipes). **Owner:** each suite's struct.
- Python (`Tests/PythonReference/`): `ref_optical_23.py` — optical golden reference; `ref_film_v2.py` — Film V2 golden reference; `render_psf_chart.py` — PSF/film chart renderer; `test_parity.py` — parity + golden-vector tests; `export_golden_vectors.py` — golden vector exporter; `conftest.py` — pytest path setup; `requirements.txt`; `golden_vectors/golden_parity_v1.json` — bundled test vectors. **Owner:** `test_parity.py` + `PLAN.md` §4–5.
