# PLAN.md — CineGlass (Final Master Specification)

> **Purpose:** Native iOS photography app built for one goal: capturing and recreating genuinely cinematic still images by physically modeling **real medium-format / full-frame lens optics (23-stage pipeline)** and **photochemical motion-picture film (V2 pipeline)**. Authored 100% on Windows and compiled into an unsigned `.ipa` via cloud macOS CI (`macos-15`) for sideloading via Sideloadly / SideStore.

---

## 1. Product Behavior & Core User Flows

### 1.1 Auto-Focal Lens Mode (Default)
Selecting a lens behaves like mounting physical cinema or medium-format glass on the camera body:
1. **Automatic 35mm-Equivalent Hardware Zoom:** Choosing any lens automatically computes the matching `AVCaptureDevice.videoZoomFactor` across the iPhone's virtual multi-camera array (Ultra-Wide, Wide, 2× Optical Crop, Telephoto) and smoothly ramps the hardware camera to that lens's 35mm-equivalent focal length (e.g., picking *Hasselblad HC 80mm F2.8* auto-zooms hardware to **51mm**; picking *Zeiss Batis 85mm F1.8* auto-zooms to **85mm**).
2. **Instant Optical Profile Binding:** Loads the lens's engraved HUD label, default open aperture, dual-sign (`Front` + `Rear`) 13×8 chromatic RGB PSF atlases, mechanical vignetting, vintage glass transmission tint, angular veiling glare, distortion LUT, and aspect-ratio frame guide (`4:3` for Medium Format HC, `3:2` / `1.85:1` / `2.39:1` for Full Frame / Cinema).
3. **Linear Capture Pipeline:** Captures uncompressed **12-bit Bayer RAW / Apple ProRAW (DNG)** alongside a processed HEIF preview, full EXIF focal length, and native `AVDepthData` (when supported by hardware).

### 1.2 Full Manual Override Mode
Users can unlock and manually adjust any parameter from the thumb-zone control strip or Darkroom drawers. Active manual overrides turn **Tungsten Amber (`#F5A623`)** and synchronize **hardware capture + optical engine + film engine** in lockstep:

| Control | Auto Behavior | Manual Override Coupling (Hardware + Compute) |
| :--- | :--- | :--- |
| **Focal Length** | Locked to selected lens's `equivalentFocalLength35mm`. | Smoothly overrides `videoZoomFactor` (`13mm`–`120mm+`). Updates effective $f_{\text{eq}}$ inside Stage 8 signed CoC math, adapts distortion LUT crop (Stage 23), and draws rangefinder brightline frame guides when extending past optical zoom limits. |
| **Aperture** | Defaults to lens's signature open stop (`physicalMinAperture` / `equivalentMinAperture`). | Range `f/0.95` – `f/16`. Shrinks physical iris radius inside the fixed front/rear lens baffles — reducing signed CoC diameter ($C \propto 1/N$), cleaning up corner cat's-eye clipping, attenuating coma flare & LoCA rims, and easing mechanical vignetting. |
| **Focus Distance** | Continuous autofocus / tap-to-focus ROI. | Locks hardware `setFocusModeLocked(lensPosition:)` on capture AND drives explicit metric focus plane $z_f$ (meters) in Stage 6, assisted by a live focus-peaking overlay. |
| **Shutter & ISO** | Continuous AE with live `EV100` readout. | Locks hardware `setExposureModeCustom(duration:iso:)`. Feeds physical `EV100` into Film V2 Light Analysis and Virtual Exposure so intentional under/over-exposure hits the negative curve and halation threshold authentically. |
| **White Balance** | Auto scene illuminant estimation. | Locks hardware WB gains OR locks the Kelvin/Tint scene illuminant passed into Film V2 CAT16 adaptation (enabling authentic tungsten-stock casts under daylight). |
| **Film Lab Timing** | Automatic 7-class scene-analyzed exposure & neutral printer lights. | Manual R/G/B Printer Lights (`0–50` cinema scale, neutral `25/25/25`), Negative Exposure Offset (`-3.0` to `+3.0` EV), Print Stock (`Kodak 2383` / `Fuji 3513`), Print Contrast, Halation Intensity, Grain Scale, and Negative/Print Fade toggles. |

### 1.3 Darkroom Re-Creation Mode (Photo Import & Re-Shoot)
- Open any past CineGlass capture (preserving original linear RAW DNG + cached depth map) OR import any photo from Photos (ProRAW, Bayer DNG, HEIF, JPEG).
- Swap the simulated lens retroactively (e.g., re-render an existing 50mm portrait through *HC 80mm F2.8*, *Q3 43mm F2*, or *Batis 85mm F1.8*).
- Tap anywhere on the frame to move the optical focus distance $z_f$ retroactively.
- Scrub aperture, film stock, printer lights, halation, and grain with fast interactive previews (~100 ms), compare Before/After with a split curtain, and export full-resolution 10-bit HEIF / 16-bit PNG / JPEG with custom lens & film EXIF metadata.

---

## 2. System Architecture & Tech Stack (Zero-macOS Authoring)

### 2.1 Core Stack
- **Language & Concurrency:** Swift 6 (strict concurrency), SwiftUI (`iOS 18.0+` deployment target; iOS 26 Liquid Glass modifiers guarded with `@available(iOS 26, *)` and `.ultraThinMaterial` dark-vibrancy fallbacks).
- **Camera Stack:** `AVFoundation` (`AVCaptureSession`, `AVCaptureVideoPreviewLayer`, `AVCapturePhotoOutput`, `AVCaptureDevice.DiscoverySession`).
- **GPU Compute:** Apple `Metal 3` (`.metal` compute kernels, `MTLHeap` memory aliasing, `rgba16Float` / `rgba32Float` / `r16Float` textures).
- **Depth Inference:** `CoreML` (`DepthPro2-s` quantized `.mlpackage` abstracted behind `DepthEstimatorProtocol`, downloaded on-demand with SHA-256 verification + offline `AVDepthData` fallback).
- **Declarative Project Config:** `XcodeGen` (`project.yml`) — eliminates `.pbxproj` conflicts and allows 100% text-based editing on Windows.
- **Local Golden Math Verification (Windows):** Python 3.11 + `numpy` + `scipy` + `pillow` + `pytest` verifying all optical PSF charts, CoC math, depth tiling, and Film V2 color science locally on Windows before macOS CI builds.
- **Cloud Build & Sideload:** GitHub Actions `macos-15` runner → compiles Swift + Metal → runs Simulator `CineGlassTests` → archives with `CODE_SIGNING_ALLOWED=NO` → packages `CineGlass-unsigned.ipa` → sideloaded from Windows via **Sideloadly** or **SideStore/AltServer**.

### 2.2 Repository Layout
```text
cineglass-ios/
├── PLAN.md
├── ROADMAP.md
├── AGENTS.md
├── project.yml
├── .github/
│   └── workflows/
│       └── build-unsigned-ipa.yml
├── .agents/
│   └── skills/
│       ├── apple-design/                     # dickwu/apple-design-skill
│       ├── mobile-ios-design/                # SwiftUI + HIG patterns
│       └── camera-avfoundation/              # AVFoundation + PhotoKit skill
├── App/
│   ├── CineGlassApp.swift
│   ├── AppState.swift
│   ├── DarkroomState.swift                   # Stage 7 Darkroom coordinator (debounced preview + export)
│   ├── DarkroomTab.swift / RenderProgressState.swift
│   ├── Info.plist
│   └── Assets.xcassets/
│       ├── AppIcon.appiconset/
│       └── AccentColor.colorset/
├── Sources/
│   ├── Camera/
│   │   ├── CameraActor.swift                 # Off-MainActor serial actor owning AVCaptureSession
│   │   ├── FocalLengthMapper.swift           # 35mm-equiv <-> AVCaptureDevice.videoZoomFactor
│   │   ├── ManualExposureController.swift    # Shutter, ISO, WB, Focus lock + EV100 telemetry
│   │   ├── PreviewViewRepresentable.swift    # AVCaptureVideoPreviewLayer + tap/pinch gestures
│   │   ├── CameraVideoRotation.swift         # Interface orientation -> preview/photo videoRotationAngle (P / LL / LR)
│   │   ├── LiveHistogramTap.swift            # ~6 fps Y-plane luma tap (64 bins, off the 60 fps preview path)
│   │   ├── LiveHistogramMath.swift           # Pure 64-bin normalization + 6 fps pacing math
│   │   ├── CapturePipeline.swift             # ProRAW/Bayer RAW + HEIF + AVDepthData + EXIF
│   │   └── CameraError.swift
│   ├── Models/
│   │   ├── LensProfile.swift                 # Physical + 35mm-equiv specs, dual-sign RGB PSF params
│   │   ├── FilmStockProfile.swift            # V2 curves, DIR matrix, 2383/3513 LUTs, grain/fade
│   │   ├── CaptureMetadata.swift             # EXIF focal length, EV100, illuminant, depth scale
│   │   └── RenderRequest.swift               # Interactive Preview vs Full Cinema Export tier
│   ├── Depth/
│   │   ├── DepthEstimatorProtocol.swift      # Swappable interface (DepthPro2 / AVDepthData / Mock)
│   │   ├── DepthPro2CoreMLEstimator.swift    # Stages 1–2: Apple `res_854x480` + fresh MLState per pass
│   │   ├── DepthPro2MetricMath.swift         # Apple f_px/(W·inverse_depth), upright padded canvas fit, effective focal, resample
│   │   ├── DepthModelCrop.swift / DepthModelOutput.swift
│   │   ├── TiledDepthFusion.swift            # Stages 3–5: Huber IRLS + cosine blend + HF fusion
│   │   ├── NativeDepthFallback.swift         # Offline AVDepthData / heuristic fallback
│   │   └── ModelDownloader.swift             # URL / local Files install, compile, optional SHA-256, delete
│   │   ├── HuggingFaceTreeParser.swift      # 1-tap apple/DepthPro2-coreml tree JSON -> files + resolve URLs
│   │   ├── HuggingFaceTreeEntry.swift / HuggingFaceFile.swift / HuggingFaceTreeError.swift
│   ├── OpticalEngine/                        # 23-Stage Physically-Based Lens Pipeline
│   │   ├── OpticalPipeline.swift             # Metal graph + MTLHeap aliasing + memory tiering
│   │   ├── PSFBaker.swift                    # Stage 7: Dual-sign RGBA16Float 13x8 PSF atlas baker
│   │   ├── DistortionLUTGenerator.swift      # Stage 23: Radial + mustache + anamorphic LUT
│   │   └── Shaders/
│   │       ├── OpticalCommon.h
│   │       ├── PSFBaker.metal                # Stage 7: RGB wavefront + front/rear baffle kernel
│   │       ├── CoCAndTileBounds.metal        # Stages 6, 8, 9
│   │       ├── PullPushInpaint.metal         # Stages 10, 11 (structure-tensor Pull-Push)
│   │       ├── SpecularExtract.metal         # Stages 12, 18 (atomic sparse highlight buffer)
│   │       ├── OcclusionLayers.metal         # Stages 13, 14 (mip bases + 4-layer discontinuity split)
│   │       ├── PSFGather.metal               # Stages 15, 19 (448 bg / 384 fg radial-rotated gather)
│   │       ├── BokehSplatRL.metal            # Stages 16, 20 (RL deconvolution + full-res RGB splat)
│   │       ├── MAPDefringe.metal             # Stage 17 (MAP silhouette unmixing + soft alpha)
│   │       └── LensFinishing.metal           # Stages 21, 22, 23 (vignette, tint, glare, LUT warp)
│   ├── FilmEngine/                           # V2 Photochemical Motion-Picture Film Pipeline
│   │   ├── FilmPipeline.swift
│   │   ├── RawDemosaic.swift                 # Step 1: Linear sRGB full-res demosaic (CIRAWFilter/AHD)
│   │   ├── LightAnalyzer.swift               # Step 2: EV100, L_A, log-avg key, 7-class, illuminant
│   │   ├── LabTimingEngine.swift             # Step 3: Auto/manual neg EV, R/G/B printer lights
│   │   └── Shaders/
│   │       ├── FilmCommon.h
│   │       ├── LightAnalysisReduce.metal     # GPU parallel histogram & luminance stats
│   │       ├── CAT16AndExposure.metal        # Steps 4, 5: CAT16 (D), clip neutral, virtual exp
│   │       ├── Halation.metal                # Step 6: Scene-linear frame-ratio PSF halation
│   │       ├── NegativeDIRGrain.metal        # Steps 7–10: gamma 0.6, DIR, sqrt(D) grain, neg fade
│   │       ├── PrintAndViewing.metal         # Steps 11–13: 2383/3513, print fade, viewing
│   │       └── PerceptualExport.metal        # Steps 14–15: Hunt (Oklab), dye matrix, highlight desat
│   ├── Pipeline/
│   │   ├── MasterRenderCoordinator.swift     # Demosaic -> Optical (23) -> Film (V2) -> Export (+ cached depth, preview source)
│   │   ├── LinearPreviewSource.swift         # ≤1024 px pre-demosaiced preview pixels for interactive edits
│   │   └── MemoryBudgetMonitor.swift         # os_proc_available_memory() tier scaling
│   ├── Storage/
│   │   ├── PhotoKitSaver.swift               # Save 10-bit HEIF/PNG/JPEG + LensModel/CineGlass EXIF
│   │   ├── DarkroomSessionStore.swift        # Local RAW + depth.bin + preview + session.json, LRU cap
│   │   ├── DarkroomSessionRecord.swift / MetricDepthCacheCodec.swift
│   │   ├── CineGlassRecipe.swift             # Saved Darkroom look (lens, aperture, stock, overrides)
│   │   ├── PhotoImportInspector.swift        # PhotosPicker import dimensions + EXIF focal length
│   │   └── PresetStore.swift                 # recipes.json persistence
│   └── UI/
│       ├── DesignSystem/
│       │   ├── ThemeTokens.swift             # Obsidian / Amber / Crimson tokens, refractive glass tints, SF Mono digits
│       │   ├── GlassModifiers.swift          # Refractive Liquid Glass (iOS 26) + .ultraThinMaterial fallback (iOS 18)
│       │   ├── AmberActiveRingModifier.swift # Glowing #F5A623 active halo
│       │   ├── FilmCanisterIcon.swift / FilmReelIcon.swift / AutoFocusBracketIcon.swift
│       │   ├── CinemaShutterButton.swift     # 72 pt silver bevel + glossy crimson core + amber progress ring
│       │   ├── GlassCircleButton.swift / ViewfinderLayoutMetrics.swift # Pure layout metrics for 375-932 pt
│       │   └── HapticsEngine.swift           # CoreHaptics mechanical barrel detents
│       ├── Viewfinder/
│       │   ├── CameraRootView.swift          # Full-bleed preview + geometric HUD (Portrait & Landscape)
│       │   ├── ViewfinderHUD.swift / ViewfinderTopBar.swift / ViewfinderPanelHost.swift
│       │   ├── PortraitBottomDeck.swift / LandscapeRightRail.swift / LandscapeBottomBar.swift
│       │   ├── FocalLengthCapsule.swift / FocalStopButton.swift / TelemetryCapsule.swift / TelemetrySegmentView.swift
│       │   ├── LiveHistogramPill.swift / LiveHistogramWaveform.swift / FormatPickerPill.swift / AutoManualToggle.swift / ManualExposureOverlay.swift / FocusModeButton.swift
│       │   ├── FilmStockPickerPopover.swift / LensApertureSheet.swift / OpticsDrawer.swift / FilmLabPopover.swift
│       │   ├── ManualScrubberPopover.swift   # Precision thumb-zone ruler + long-press reset
│       │   ├── FrameGuideOverlay.swift       # Curved corner brackets, guide ratios, rangefinder crop, reticle
│       │   └── FocusReticleView.swift        # Open-center crosshair + translucent distance readout
│       ├── Darkroom/
│       │   ├── DarkroomEditorView.swift      # ~65% canvas + floating glass top controls + glass editing dock
│       │   ├── DarkroomTopBar.swift / DarkroomCanvasView.swift / DarkroomLibraryView.swift
│       │   ├── DarkroomBottomPanel.swift / DarkroomTabBar.swift
│       │   ├── LensEditorPanel.swift         # 6 lenses, virtual aperture, pipeline mode
│       │   ├── FilmLabSheet.swift            # Film stocks, negative EV, printer lights RGB, contrast, halation, grain, fade
│       │   ├── PrinterLightsEditor.swift / RecipesPanel.swift
│       │   ├── CompareSplitView.swift        # Before/After swipe curtain
│       │   ├── FocusTargetReticle.swift      # Retroactive amber open-center reticle + metric readout
│       │   └── RenderProgressHUD.swift       # Refractive glass live stage readout + depth badge
│       └── Onboarding/
│           ├── ModelDownloadSheet.swift      # 1-tap Hugging Face install + Files import + custom mirror + remove
│           └── ModelInstallerModel.swift     # @Observable model installer state
├── Resources/
│   ├── LensProfiles/
│   │   ├── hc_50_f35.json                    # Hasselblad HC 50mm F3.5 II (31mm F2.2 equiv)
│   │   ├── hc_80_f28.json                    # Hasselblad HC 80mm F2.8    (51mm F1.7 equiv)
│   │   ├── hc_150_f32.json                   # Hasselblad HC 150mm F3.2   (93mm F2.0 equiv)
│   │   ├── leica_q_28_f17.json               # Leica Q 28mm F1.7          (28mm F1.7)
│   │   ├── leica_q3_43_f2.json               # Leica Q3 43 43mm F2        (43mm F2.0 APO)
│   │   └── batis_85_f18.json                 # Zeiss Batis 85mm F1.8      (85mm F1.8)
│   └── FilmStocks/
│       ├── vision3_500t_2383.json
│       ├── vision3_250d_2383.json
│       ├── vision3_500t_3513.json
│       └── archival_faded_print.json
└── Tests/
    ├── CineGlassTests/
    │   ├── CineGlassSmokeTests.swift
    │   ├── FocalLengthMapperTests.swift
    │   ├── DepthTilingMathTests.swift
    │   ├── CoCAndPSFTests.swift
    │   ├── FilmV2ColorMathTests.swift
    │   ├── LensProfileDecodingTests.swift
    │   └── DarkroomSessionTests.swift          # Stage 7 session store, presets, state, Depth Pro 2 alignment
│   │   ├── ViewfinderLayoutBoundsTests.swift # Stage 8 layout bounds (375-932 pt), histogram math, HF tree parser
    └── PythonReference/                      # Local Windows verification suite
        ├── requirements.txt
        ├── render_psf_chart.py               # Renders 6x6 Front/Rear PSF sheets + 1/40 size strip
        ├── ref_optical_23.py
        ├── ref_film_v2.py
        └── test_parity.py
```

---

## 3. Camera Engine & Auto-Focal Hardware Mapping (`Sources/Camera/`)

### 3.1 Concurrency & Performance Rules
- **Single-Owner `CameraActor`:** Dedicated Swift `actor` owns `AVCaptureSession`, `AVCaptureDeviceInput`, and `AVCapturePhotoOutput`. Zero `AVFoundation` calls on `MainActor`.
- **Fast First Frame (<400 ms):** Kick off `CameraActor.prepareAndStart()` immediately on app startup before loading secondary sheets or PhotoKit assets.
- **Zero-Latency Viewfinder:** Default strictly to `AVCaptureVideoPreviewLayer` for native 60 fps HDR preview. Never run the 23-stage Metal pipeline per live preview frame.

### 3.2 Exact 35mm-Equivalent Zoom Mapping (`FocalLengthMapper.swift`)
Queries `.builtInTripleCamera` → `.builtInDualWideCamera` → `.builtInDualCamera` → `.builtInWideAngleCamera`, reading native wide 35mm focal length ($f_{\text{wide}}$, typically `24mm` or `26mm`) and `virtualDeviceSwitchOverVideoZoomFactors` ($z_{\text{wideSwitchOver}}$, typically `2.0` on Ultra-Wide + Wide devices):

$$\text{desiredZoom} = \frac{f_{\text{target, 35mm}}}{f_{\text{wide, 35mm}}} \times z_{\text{wideSwitchOver}}$$

- On a modern iPhone Pro (`wide = 24mm`, `wideSwitchOver = 2.0`, `2× optical crop = 48mm @ zoom 4.0`, `5× tele = 120mm @ zoom 10.0`):
  - `Leica Q 28mm` → `28mm` → `zoom = 2.333`
  - `HC 50mm F3.5 II` → `31mm` → `zoom = 2.583`
  - `Leica Q3 43` → `43mm` → `zoom = 3.583`
  - `HC 80mm F2.8` → `51mm` → `zoom = 4.250` (engages crisp 48mm 2× optical crop + 1.06×)
  - `Zeiss Batis 85mm` → `85mm` → `zoom = 7.083`
  - `HC 150mm F3.2` → `93mm` → `zoom = 7.750`
- **Auto vs. Manual Ramp:** Switching lenses in Auto mode uses `device.ramp(toVideoZoomFactor:withRate: 8.0)`. Scrubbing Manual Focal sets `device.videoZoomFactor` directly for zero latency.
- **Rangefinder Crop Fallback:** If a non-Pro iPhone lacks a long telephoto lens, clamp hardware zoom to the cleanest lossless optical factor and apply the remaining crop digitally inside the optical pipeline while rendering a crisp rangefinder brightline frame in the viewfinder.

---

## 4. 23-Stage Computational Optical Engine (`Sources/OpticalEngine/` + `Sources/Depth/`)

### 4.1 Radiometric Execution & Quality Tiers
- **Pipeline Order:** Scene-linear light flows `RAW Demosaic → CAT16 + Virtual Exposure → 23-Stage Optical Engine → Film V2 Halation through Export` (so optical bokeh, specular bokeh balls, and veiling glare operate on true scene-linear `RGBA16Float` radiance before hitting the negative emulsion). Users may also toggle `Optical-Only` or `Film-Only` bypasses.
- **Interactive Darkroom Scrub Tier (1024 px long edge, ~80–150 ms):** Uses cached Stages 1–5 fused depth map, 64 bg / 48 fg PSF samples, skips RL iterations.
- **Full Cinema Export Tier (up to 12 MP, ~3–7 s):** Runs all 23 stages in full precision with `MTLHeap` texture aliasing.

### 4.2 Stage-by-Stage Specification

#### Group A — Depth & Focus (Stages 1–9)
1. **Distance Baseline (`DepthPro2CoreMLEstimator.swift`):** Run `depthpro2-s_w4.mlpackage` (`854×480` float16) on the upright cropped working frame for globally consistent metric depth $D_{\text{global}}$. Preprocessing is upright and aspect-preserving inside the model `W×H` canvas (inactive portrait sidebars padded with neutral mid-grey `0.5` in sRGB `[0, 1]`, never edge-smeared, never a 90° rotated portrait, never an anamorphic squash), converts scene-linear pixels to display-referred sRGB in the model's `[0, 1]` float16 RGB input contract (Apple `depthpro2-*_w4.mlpackage` / `depthpro2-fov_512x896.mlpackage` both expect `[0, 1]`), and logs `depth:input src= model= active= rotated=false srgb=true range=0..1 min= max= focal35mm= fPx=`. Every independent pass (global / tile / FOV / each photo) creates a fresh `MLState` via `model.makeState()`. `f_px` is the effective focal of the actual cropped image (`physicalBaseFocal * cropZoom` adjusted by the aspect long-axis crop and active padded canvas edge), e.g. a Q3 43 crop of the 24 mm Main sensor uses 43 mm, not 24 mm. EXIF/effective focal primary; model FOV head fallback.
2. **Super-Resolution via 3×3 Tiling:** Partition image into **3×3 overlapping tiles** (20% overlap) and run `DepthPro2-s` **sequentially inside `autoreleasepool {}`** for ~2.3× effective depth resolution without spiking RAM.
3. **Scale & Shift Alignment (`TiledDepthFusion.swift`):** Solve per-tile affine transform $(a_t, b_t)$ aligning tile depth to $D_{\text{global}}$ via **Huber IRLS** ($\delta = 0.05$); reject unstable tiles ($a_t \le 0$ or $R^2 < 0.6$) back to $D_{\text{global}}$.
4. **Seam Removal:** Composite aligned tiles with separable 2D **raised-cosine weights** across overlap bands and normalize by weight sum.
5. **Metric Distance + Sharp Contour Fusion:** Compute residual $\Delta = D_{\text{tiled}} - \text{Upsample}(D_{\text{global}})$, strip low-frequency drift $\Delta_{\text{low}}$ via wide Gaussian filter, and add only high-frequency contour detail onto the metric baseline: $D_{\text{fused}} = \text{Upsample}(D_{\text{global}}) + (\Delta - \Delta_{\text{low}})$.
6. **Focus Plane Selection (`CoCAndTileBounds.metal`):** Read median metric depth $z_f$ at tap-to-focus coordinate (or manual focus slider distance).
7. **Dual-Sign Chromatic 13×8 RGB PSF Atlases (`PSFBaker.swift` + `PSFBaker.metal`):**
   - Bake **two separate** `13 × 8` `RGBA16Float` atlases (`49×49` texels per cell): `frontPSFAtlas` (`CoC < 0`) and `rearPSFAtlas` (`CoC > 0`), with the top of each kernel aligned radially outward toward the frame corner.
   - Evaluate three wavelength channels (**R 656 nm, G 587 nm, B 486 nm**) for physically accurate **Longitudinal Chromatic Aberration (LoCA)** (violet/magenta outer rim in front bokeh, green/yellow-green outer rim in rear bokeh; suppressed on APO glass) plus corner **Lateral CA**.
   - Model independent **front-element & rear-baffle mechanical clipping circles** whose clipping direction flips across focus (reproducing HC 50mm's horizontal-boat front vs. vertical-shield rear bokeh, Batis 85mm's symmetric front cat's-eye vs. flat-bottom rear D-dome, and HC 80mm's round rear corner retention).
   - Model radial **Seidel spherical aberration ($W_{040}$)**, **sagittal/tangential coma ($W_{131}$)** (reproducing Leica Q 28mm's rear coma "jellyfish skirt" from 30–97% field height and Q3 43's feathered lower glow), and **astigmatism ($W_{222}$)** scaled cleanly as aperture stops down.
   - Normalize strictly per RGB channel ($\sum R = \sum G = \sum B = 1.0$) to preserve white balance.
8. **Contour-Aligned Signed CoC (`CoCAndTileBounds.metal`):** Refine inverse depth $1/z$ with a **5×5 joint bilateral/guided filter** guided by source luma, then compute physically scaled signed CoC using 35mm-equivalent focal length $f_{\text{eq}}$ and aperture $N_{\text{eq}}$:
   $$\text{CoC}_{\text{mm}}(z) = \frac{f_{\text{eq}}^2}{N_{\text{eq}}(z_f - f_{\text{eq}})} \cdot \frac{z - z_f}{z}, \quad \text{CoC}_{\text{px}} = \text{CoC}_{\text{mm}} \cdot \frac{W_{\text{px}}}{36.0}$$
   *(This automatically yields the exact physical entrance-pupil bokeh size ratio at 1/40 magnification: `HC 50 < Q 28 < Q3 43 < HC 80 < HC 150 < Batis 85`.)* The pure golden formula (`SignedCoCMath`, Python reference) stays exact; the GPU kernel applies a gentle focus-plane deadzone and a monotonic soft-knee hyperbolic-tangent compression $f(m)=M\tanh(m/M)$ (asymptote $M \approx 4\%$ of the long edge, Stage 9B-Fix-3) so close-focus macro falloff is smooth instead of hard-clamping into one blob.
9. **Tile Max-PSF Bounding & Dilation:** Compute per-`16×16`-tile max bg/fg PSF radius and dilate across neighbors to tightly bound gather/splat loops.

#### Group B — Background Reconstruction & Bokeh (Stages 10–13, 15–16)
10. **Pull-Push Background Inpainting (`PullPushInpaint.metal`):** Mask foreground (`CoC < -0.5 px`, 2 px dilation) and fill occluded background holes with a multi-resolution Pull-Push pyramid.
11. **Structure-Tensor Line Preservation:** Compute smoothed 2×2 structure tensor $J = \nabla I \nabla I^T$ along hole borders, propagate orientation inward, and steer Push taps anisotropically along straight background edges.
12. **Background Specular Extraction (`SpecularExtract.metal`):** Separate linear-space bright point highlights (`CoC > 1.5 px`) from diffuse background into a sparse GPU `MTLBuffer` (atomic counter, capped at `65,536` strongest points).
13. **Mipmap Base Construction (`OcclusionLayers.metal`):** Build mipmap pyramids for inpainted background and separated foreground to accelerate wide bokeh gathers without aliasing.
15. **Background PSF Gather — 448 Samples (`PSFGather.metal`):** For each pixel, interpolate `rearPSFAtlas` at normalized radius/field height, rotate the kernel along the radial frame vector $\theta = \text{atan2}(y - c_y, x - c_x)$, and execute a **448-sample** stratified gather with mip selection and depth-aware occlusion rejection.
16. **Background Specular Bokeh Splatting + RL Deconvolution (`BokehSplatRL.metal`):** Run **3–5 iterations of Richardson-Lucy deconvolution** on bright specular patches to strip native iPhone lens blur, then additively splat full-resolution RGB `rearPSFAtlas` bokeh balls scaled by `CoC_point`.

#### Group C — Foreground Occlusion, Defringing & See-Through Blur (Stages 14, 17–20)
14. **Discontinuity-Only 4-Layer Occlusion Split (`OcclusionLayers.metal`):** Histogram CoC depth jumps ($|\nabla \text{CoC}| > \tau$) and partition foreground strictly at true discontinuities into **at most 4 layers** (`L0` farthest → `L3` nearest).
17. **MAP Silhouette Color Decomposition & Soft-Alpha Defringing (`MAPDefringe.metal`):** Along foreground edges, solve MAP unmixing $\mathbf{C}_{\text{obs}} = \alpha\mathbf{F} + (1-\alpha)\mathbf{B}$ using local foreground statistics and Stage 10/11 inpainted background $\mathbf{B}$ to eliminate edge halos and compute clean soft $\alpha$.
18. **Foreground Specular Preparation (`SpecularExtract.metal`):** Extract foreground point highlights (`CoC < -1.5 px`) into a dedicated foreground specular buffer.
19. **Far-to-Near See-Through Foreground Gather — 384 Samples (`PSFGather.metal`):** Inpaint behind each layer, gather translucent blur with **384 samples** modulated by radially rotated `frontPSFAtlas`, and composite strictly **far-to-near** (`over` operator) so defocused foreground objects reveal the background naturally.
20. **Foreground Specular Bokeh Splatting (`BokehSplatRL.metal`):** Splat foreground specular RGB bokeh balls at full resolution onto their respective foreground layers using `frontPSFAtlas`.

> **Stage 9B-Fix-2D high-resolution bokeh field note:** For working frames whose long edge exceeds `2048 px` (e.g. the 6000 px / 24 MP full-cinema export), Stages 10–20 execute the bokeh field at ≤2048 px long edge with signed CoC scaled into field pixels (`bokehFieldCocDownsampleKernel`), then `bokehFieldCompositeKernel` composites native full-resolution in-focus pixels (Stage 9B-Fix-3: |CoC| ≤ 0.5 px keeps 100 % native detail) with the upsampled field bokeh. `psfGather` uses CPU-precomputed Vogel offsets, hardware bilinear sampling, and bounded row-band command buffers (≤512k px per buffer); splat accumulation is row-banded with a 256-entry per-pixel traversal cap, at most 2,048 strongest splat points and 2M tile entries; every awaited `OpticalPipeline` Stage 6–23, CoC, crop and Film V2 command buffer has a 20 s timeout with full `status`/`error` checks (Stage 7 `PSFBaker`/`PatentRayTracePSFBaker` awaits remain a recorded follow-up). Frames ≤2048 px run the original full-resolution path unchanged. This supersedes the fixed full-resolution 448/384-sample gather wording above only for >2048 px frames; sample counts (448 bg / 384 fg at full export, 64/48 interactive) are unchanged.
>
> **Stage 9B-Fix-3 optical bokeh cleanliness note:** (1) Pre-Stage 6 depth refinement is a true He et al. **Fast Guided Filter** at a ≤1024 px working guide grid (separable box radius 1…16 working px, default 10, linear `(a, b)` upsample + `clamp(a·luma_hi + b)` at full resolution) instead of a fixed radius-2 joint bilateral pass. (2) The full-resolution composite now hands off seamlessly into the field with a dynamic band `1.5/fieldScale … 3.5/fieldScale` (≈4.4 → 10.3 px at 6000 px) and a 16-tap full-resolution Vogel micro-disc gather with two-sided signed-CoC depth rejection (closer taps for background/near-focus pixels, farther background taps for foreground pixels) in `0.5 < |CoC| ≤ handoffMax`, dispatched in ≤512k-pixel row bands like the Stage 15/19 gathers. (3) Specular extraction thresholds adapt to the scene P70 guide scale (≈1.6× mid-white, clamped 0.15–2.0, plus 1.8× local mean) and the gather weight table blends a normalized flat-top aperture disc with the lens atlas (energy conserved per column) so highlights render as clean uniform circular discs. (4) Foreground support is a soft-alpha dilated shoulder and continuous-depth foreground histograms with discontinuity evidence are stratified into 2–3 equal-mass layers instead of collapsing to `layers = 1`. (5) On full exports the resident Depth Pro 2 CoreML model is unloaded right after the guided depth pass, before optical/film finishing and encode allocate their heaps (the next depth pass reloads it lazily).

> **Stage 9B-Fix-3C hang-telemetry & timeout-ordering note:** (1) Every pre-`optical:coc` GPU pass now emits flush-immediate sub-stage breadcrumbs on full exports only — `CoCAndTileEngine.process` logs `coc:luma-hist` (p70 + bins) → `coc:map` → `coc:tiles`, and `partitionForegroundLayers` logs `coc:depth-hist` → `coc:layers` (elapsed ms, command-buffer status, RAM) — so the window between `optical:psf` and `optical:coc` can never be a black box again (interactive previews stay quiet). (2) `commitAndAwaitMetalCommandBuffer` now arms its 20 s timeout **before** `MTLCommandBuffer.commit()` and runs it as a detached task (`awaitMetalCommandGate`), so the timeout outcome can no longer be suppressed by a blocking commit or a pinned caller actor (the `optical:error ... timed out after 20000ms` path is thrown once `commit()` returns); `GuidedDepthUpsampler.upsample` (test helper) routes through the same timed await with no blocking `waitUntilCompleted()`. (3) CoC inputs are hardened: non-finite `maxCoCPx` overrides fall back to the soft-knee default, `searchRadiusTiles` is clamped to 1…64, pixel/tile products use overflow-checked math, and `guideScaleFromHistogram` / `stratifiedLayerCenters` guard empty/flat/zero-mass/NaN/Inf histogram and edge inputs.

> **Stage 9B-Fix-3D post-`coc:tiles` / pre-`optical:coc` gap note:** (1) Buffer #7 is the Stage 9b CoC `tileDilate` command buffer counted by the parent `OpticalTelemetryRecorder` together with the pre-Stage 6 guided depth pass (1 guided + 6 CoC = 7; frames without guided depth log the same `buffers=` on `coc:tiles` and `optical:coc` — 6 auto-focus / 5 manual-focus — and any pre-CoC setup resample also lands in the parent's `coc` counters). (2) The Stage 6–9 PSF bake and CoC engine now run **sequentially** on the `OpticalPipeline` actor instead of racing two `async let` child tasks across the shared `PSFBaker` and `CoCAndTileEngine` actors — the concurrent `async let` join was the only un-timed, un-logged suspension point in the gap, so a stalled child completion/join resumption could bypass the 20 s command-buffer timeout silently. Every CoC/PSF/guided pass still commits through `commitAndAwaitMetalCommandBuffer`. (3) Zero-blind-spot telemetry on both tiers: the CoC engine logs per-pass `gpuMs` on `coc:luma-hist`/`map`/`tiles` and a final `coc:post-tiles` (gpuMs=0) before returning (`fullCinemaExport` only); the parent logs `optical:coc-join` (`join=resumed` + `lens=`, immediately after the CoC await) and `optical:coc-prep` (`lens=`, after arena alias + tile-bounds copy + sampling/field policy, before `optical:coc`), and `optical:coc` also carries `lens=`, all with `elapsedMs`/`gpuMs`/`status`/`buffers`/`ramMB` — the buffer count is identical on join/prep/`optical:coc` (no hidden GPU pass in the gap). (4) Terminal guard: `OpticalPipeline.render` emits flush-immediate `optical:cancelled` (stage/buffers/elapsed/RAM/dims) on `CancellationError` and via a `defer` fallback if the render ever unwinds without `optical:done`; `optical:error` now carries `stage=` + `dims=`. Stage-boundary `Task.checkCancellation()` checks stop superseded Darkroom preview renders from piling onto the shared optical actors.

> **Stage 9D-Fix depth pipeline hardening note:** (1) `DepthPro2CoreMLEstimator` now preprocesses the upright cropped working frame with an aspect-preserving padded fit (`DepthModelCanvasFit`), display-referred sRGB **`[0, 1]`** float16 normalisation (no `2*sRGB - 1` `[-1, 1]` transform; neutral mid-grey `0.5` padding on inactive sidebars), and effective cropped focal (`physicalBaseFocal * cropZoom`, aspect-adjusted; Q3 43 = 43 mm) computed via `DepthPro2MetricMath.effectiveFocalLength35mm` / `canvasModelFocalLengthPx`; unpad via `resampleUnpaddedDepth`. Cached session depth maps are stored in the upright cropped working frame (legacy full-sensor raw maps migrate once via `AspectCropper.cropDepthMap`). (2) `GuidedDepthUpsampler` is a strictly convex disparity-space (`1/z`) JBU with tone-encoded RGB colour-affinity weights, local coarse `[min,max]` bounds, and a winner-take-all cliff snap strictly confined to a 1-coarse-texel boundary band with geometric-side ownership (dark pixels are never pulled farther onto dark backgrounds) and optional continuous Vision person alpha-matte weighting — no overshoot spikes, flying-pixel rings, or luminance texture copying. (3) `VisionPersonDepthFusion` adds hybrid Depth Pro 2 + Apple Vision person/hair matting (`VNGeneratePersonSegmentationRequest .accurate` + `VNDetectFaceRectanglesRequest` on the upright sRGB cropped image, 0 MB download, ANE) with physically plausible in-mask depth repair (confident person core anchored by face bbox / near-quartile disparity, harmonic in-mask fill of dropped hair/dark-cloth predictions, continuous `[0, 1]` alpha matte preserved for the JBU); toggle in Settings → Darkroom & Export → Portrait Hair Refinement (Vision Person/Hair Matting, default ON). (4) `bokehFieldCompositeKernel` uses a field-resolution foreground spill-coverage texture (`foregroundCoverageAccumulateKernel`) so in-focus background pixels inside an out-of-focus dark foreground's spill keep the blurred field (no sharp CoC≈0 white rim), micro-gather falls back to sharp when fewer than 8/16 taps accept, and `specularDetectKernel` rejects background points whose 11×11 patch touches a depth cliff (no dark crusty stippling). (5) Tier B memory anchors are calibrated to iPhone 17 Pro Max telemetry (~900 MB @854×480 / ~2.4 GB @1280×720); `DepthPro2TierPolicy.resolvedFunction` applies the live available-memory step-down, the Settings header and Darkroom export upgrade decision share it, and Darkroom export re-estimates when the resolved export bucket exceeds the cached preview bucket. (6) `Stage9DTests` covers Q3 43 43 mm focal parity, upright portrait pack/unpad, the 0.4 m/2.6 m guided cliff, Tier B 6 GB available-RAM fit, the `[0, 1]` input + neutral padding contract, the synthetic Vision fusion repair, and the dark-hair-next-to-dark-wall guided JBU test.

> **Slice 9D-Fix-3 Live View Depth Experiment Lab note:** Settings (`ModelDownloadSheet`) exposes four strict no-fallback approaches: Off, Approach 1 stock `depthpro2-s_w4.mlpackage` `res_640x360` with persistent `w4` `MLState`, Approach 2 dedicated compact `depthpro2-s-compact_w4.mlpackage` (288×384, HTTPS URL download or Files `.mlpackage`/`.zip` import into its own compiled slot), and Approach 3 `AVCaptureDepthDataOutput` on the `builtInLiDARDepthCamera` → `builtInTripleCamera` → `builtInDualWideCamera` virtual device (processed HEIF 12MP only; RAW/24/48MP show the sharp-preview banner). Missing models are blocked with exact Download/Import prompts and never fall back to another approach; `LiveDepthCoordinator` runs neural approaches on `DepthPro2WorkerQueue` with latest-frame-wins dropping, resets `MLState` on lens switch/resume, unloads on `camera:paused reason=darkroom`, pauses at thermal `.serious`, and logs `live-depth:start|frame|blocked|unloaded`. `LiveDepthBokeh.metal` runs a single 16-tap depth-aware Vogel-disc gather (or Inferno heatmap) at half preview resolution from aperture/focus plane and never runs Optical23; Edit/Darkroom keeps Depth Pro 2 B + Vision Person/Hair Matting + Optical23.

> **Stage 9D-Fix-4 Settings redesign note:** `ModelDownloadSheet` is a clean photographer-facing sheet: **Viewfinder** (Live Depth `Off` / `AI Depth` / `AI Fast` / `LiDAR` radio rows with strict activation gating intact + `Lens Blur` | `Depth Map` preview mode only when Live Depth != Off), **Darkroom & Export** (Portrait Hair Refinement toggle, Depth Engine `Light/Pro/Ultra/Max` 2×2 selector with direct uninstall-free download, Detail Level `Auto/Fast/Balanced/Sharp/High/Max` menu + capped-only footnote), **Storage** (downloaded size + confirmed Remove Downloaded Models) and a collapsed **Advanced** disclosure (Live Performance Pill, Compact Live Model HTTPS `.zip` installer, Manual Model Install + Custom Mirror, Active Model & Perspective Calibration FOV Head reinstall rows, engine summary/self-test/unload, Debug Logs). Zero developer jargon on the main screen (errors and view-model copy sanitized); no `LiveDepthCoordinator` / `VisionPersonDepthFusion` / `CameraActor` logic changes.

> **Stage 9B-Fix-3E Release-`-O` gap note:** (1) The `optical:coc-join` to `optical:coc-prep` window (arena alias, progress emit, dimension guard, CoC ceiling, inverse-depth release, dilated tile-bounds copy into its shared `MTLBuffer`, pre-sampled budget lookup, field policy) carries no awaits, no GPU submissions and no unbounded loops, but the Release (`-O`) simulator run of the new CI gate still hung inside it - between the temporary `optical:coc-gap-release` and `optical:coc-gap-tilecopy` breadcrumbs - so the `cocResult.dilatedTileBounds.withUnsafeBytes { ... cocResult.dilatedTileBounds.isEmpty ... copyMemory }` closure (which captured the `var cocResult`) was replaced by a plain closure-free, aliasing-free per-record loop into `tileBoundsBuffer.contents().bindMemory(to: TileBoundsRecord.self, capacity:)` (byte-identical 16-byte record layout). The temporary nine `optical:coc-gap-*` per-step breadcrumbs were removed in Stage 9C after the physical iPhone 17 Pro Max verified the fix (clean `optical:enter -> setup -> coc-start -> psf -> coc-join -> coc-prep -> coc -> pullpush -> bokeh -> composite -> done` chain plus `coc:*` full-export metrics remain). (2) `render` and the Stage 7 PSF bake install their `OpticalTelemetryContext` task-local recorders from nonisolated static helpers (`renderWithTelemetryRecorder` / `bakeAtlasesWithTelemetryRecorder`) instead of inline actor-isolated `TaskLocal.withValue` closures, removing the Swift 6.4.0-6.4.3 `-O` `OptimizeHopToExecutor` hop-back hazard for actor-isolated closures passed to `nonisolated(nonsending)` SDK functions (swift#92915, fixed by swift#93358 in Swift 6.4.4) - a hazard that does not exist on the Swift 6.3.3 toolchain CI now selects on `macos-26`. (3) The device-only `os_proc_available_memory()` budget query is sampled once after the Depth Pro 2 unload and immediately before the CoC engine allocates its luma / inverse-depth / CoC textures (the 9B-Fix-3D memory state the gather-sample tier is calibrated against) instead of inside the instrumented gap. (4) CI adds a Release (`-O`) targeted run of `Stage9BFix2Tests` on `macos-26` (Xcode 26.6 / Swift 6.3.3 / iOS 26.5 SDK; the dedicated `xcode-27` pool suffered hosted-runner capacity timeouts), because the Debug suite compiles with `-Onone` and cannot see Release-only optimizer defects. (5) Stage 9B-Fix-3 (3 / 3B / 3C / 3D / 3E) is device-verified on iPhone 17 Pro Max: 462 ms full 24 MP optical render, 771 MB RAM drop on the early Depth Pro 2 unload, 0 ms `optical:coc-join` → `optical:coc-prep` gap.

#### Group D — Optical Finishing (Stages 21–23)
21. **Mechanical Vignetting & Glass Tint (`LensFinishing.metal`):** Apply $\cos^4\theta$ + aperture-dependent mechanical barrel vignetting plus lens-specific spectral glass tint.
22. **Angular Veiling Glare (`LensFinishing.metal`):** Blur downsampled linear frame with an angular glare map and additively blend to recreate vintage flare/veiling contrast drop.
23. **Distortion LUT Warp (`LensFinishing.metal`):** Warp final frame through a precomputed `RG32Float` Brown-Conrady/mustache distortion LUT with Catmull-Rom bicubic resampling.

---

## 5. V2 Physical Motion-Picture Film Pipeline (`Sources/FilmEngine/`)

All 15 steps execute in floating-point linear, analytical density, and Oklab color spaces:

1. **RAW Demosaic (`RawDemosaic.swift`):** Full-res linear sRGB primaries via neutral `CIRAWFilter` (zero boost, zero NR, zero tone mapping) or Metal AHD demosaic; inverse EOTF + shoulder recovery for non-RAW imports.
2. **Light Analysis (`LightAnalyzer.swift` + `LightAnalysisReduce.metal`):** Compute `EV100`, adapting luminance $L_A$, log-average key, backlight / high-key / specular ratios, **7-class luminance zone weights**, and scene illuminant chromaticity.
3. **Lab Timing (`LabTimingEngine.swift`):** Derive or override negative exposure offset $\Delta\text{EV}_{\text{neg}}$, **R/G/B Printer Lights** (`0–50`), print contrast, and saturation.
4. **Chromatic Adaptation CAT16 + Clip Neutralization (`CAT16AndExposure.metal`):** Scene illuminant → film balance illuminant (`5500K` / `3200K`) using **CAT16 with incomplete adaptation degree $D$**, plus sensor clip neutralization.
5. **Virtual Exposure + Sensor Clip Extension:** Exact linear re-exposure $\mathbf{E} = \mathbf{E}_{\text{lin}} \cdot 2^{\Delta\text{EV}_{\text{neg}}}$ + smooth rational highlight shoulder extension above sensor clip.
6. **Halation (`Halation.metal`):** Scene-linear red/orange anti-halation scatter using a **frame-ratio scaled radial PSF** (resolution-independent).
7. **Negative Characteristic Curves (`NegativeDIRGrain.metal`):** Per-layer R/G/B H&D curves ($\gamma \approx 0.6$, long latitude) mapping $\log_{10} H \to \mathbf{D}_{\text{neg}}$.
8. **DIR Couplers:** Micro-contrast edge adjacency effect + density-dependent 3×3 interlayer color correction matrix in negative density space.
9. **Physical Film Grain:** Inject spatially clumped noise in **negative density space** with $\sigma \propto \sqrt{D}$; natural midtone grain peaking emerges organically from the steeper midtone slope of the print curve.
10. **[Fade: Negative Stage]:** Optional aged-negative base+fog lift and shoulder softening.
11. **Print Stage — Kodak 2383 / Fuji 3513 (`PrintAndViewing.metal`):** Apply R/G/B printer light offsets and evaluate calibrated **2383** or **3513** print curves to obtain print transmittance $T = 10^{-\mathbf{D}_{\text{print}}}$.
12. **[Fade: Print Dye]:** Optional vintage dye fade (differential cyan-first attenuation).
13. **Viewing Conditions:** Surround gamma compensation, optical projection flare, and black-point tightening.
14. **Perceptual Model — Hunt Effect in Oklab (`PerceptualExport.metal`):** Convert to **Oklab** and apply dark-luminance chroma attenuation so shadows retain rich filmic neutrality.
15. **sRGB/P3 Dye Matrix + Highlight Desaturation + Export:** Calibrated dye-to-display matrix + gentle highlight desaturation roll-off → 10-bit HEIF / 16-bit PNG / JPEG with custom EXIF metadata.

---

## 6. Calibrated Real-Glass Launch Roster & Film Stocks (`Resources/`)

### 6.1 Six Launch Lenses (Calibrated to Real-Glass Front/Rear PSF Charts)
| Lens ID | HUD Engraving | Format | Auto-Zoom (`f_35mm`) | Equiv. Open Stop | Front Bokeh (`CoC < 0`) | Rear Bokeh (`CoC > 0`) |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `hc_50_f35` | **HC 50mm F3.5 II** | Medium Format | **31mm** | **f/2.2** | Violet rim, warm orange inner clipped arc, horizontal boat cat's-eye (70–97%) | Yellow-green rim, flips into vertical horseshoe/shield shape (70–97%) |
| `hc_80_f28` | **HC 80mm F2.8** | Medium Format | **51mm** | **f/1.7** | Soft bright center, violet rim, smooth narrow horizontal cat's-eye (85–97%) | Creamy soft-edged disk, green rim, stays remarkably round to 97% corner |
| `hc_150_f32` | **HC 150mm F3.2** | Medium Format | **93mm** | **f/2.0** | Uniform disk, crisp purple rim, clean faceted barrel clip (70–97%) | Large creamy uniform disk, yellow-green rim, gentle wide oval at 97% |
| `leica_q_28_f17` | **Q 28mm F1.7** | Full Frame | **28mm** | **f/1.7** | Red-orange outer rim, strong asymmetric crescent/bowl distortion (50–97%) | Cyan-green rim with pronounced lower coma skirt ("jellyfish flare") (30–97%) |
| `leica_q3_43_f2` | **Q3 43 43mm F2** | Full Frame | **43mm** | **f/2.0** | Near-APO crisp uniform disk, minimal rim tint, tight symmetrical cat's-eye | Ultra-clean APO disk with subtle feathered lower tail (50–85%), slim cat's-eye |
| `batis_85_f18` | **Batis 85mm F1.8** | Full Frame | **85mm** | **f/1.8** | Largest entrance pupil; violet rim, yellow/blue lateral CA cat's-eye (85–97%) | Largest rear bokeh ball; green rim, flat-bottomed D-dome clip (70–97%) |

*(Stage 11B Cinema Lens Pack V2 — 4 additional physically modeled lenses in `Resources/LensProfiles/cinema/`, 30-lens total catalog: `panavision_c_40_t2` Panavision C-Series 40mm T2.0 (2.0× anamorphic, cool-cyan HDR streak), `cooke_ana_50_t23` Cooke Anamorphic/i 50mm T2.3 (1.8× anamorphic, feathered PSF rim, warm streak), `helios_44_2_58_f2` Helios 44-2 58mm f/2.0 (Biotar tangential swirl, strong wide-open cat's-eye cleaned by f/5.6–f/8, 8-blade), `petzval_85_f17` Petzval 85mm f/1.7 (strong outer-field tangential vortex, soap-bubble rim, corner cat's-eye). Canonical schema adds backward-compatible neutral-default fields `anamorphicSqueeze` (1.0), `catsEyeStrength` (0.0), `tangentialSwirl` (0.0), `anamorphicStreakStrength` (0.0), `anamorphicStreakTint` `(0.35, 0.72, 1.0)`; existing 26 spherical lenses stay strictly neutral/bit-identical. `Lens: None` remains first; selecting an anamorphic lens never overrides the user's aspect ratio and works with 2.39:1.)*

### 6.2 Four Launch Film Stocks
1. `vision3_500t_2383` — 3200K Tungsten Negative (`γ=0.60`, strong halation, medium grain) → **Kodak 2383**.
2. `vision3_250d_2383` — 5500K Daylight Negative (`γ=0.60`, subtle halation, fine grain) → **Kodak 2383**.
3. `vision3_500t_3513` — 3200K Tungsten Negative → **Fuji 3513** (emerald shadows, velvety highlights).
4. `archival_faded_print` — Daylight Negative with **Negative Fade** + **Print Dye Fade** enabled.

---

## 7. Camera UI/UX & Apple HIG Design System (`Sources/UI/`)

- **Required Skills:** `apple-design-hig` (`dickwu/apple-design-skill`) for HIG / contrast (`≥ 4.5:1`) / touch-target (`≥ 44×44 pt`) / Liquid Glass audits, `swiftui-pro` (`twostraws/SwiftUI-Agent-Skill`), and the native-craft allowlist of Emil Kowalski skills (design-engineering, apple-design, animate, choreograph, gestures, interrupt-ui, review-animations, break-ui).
- **Visual Language (UI Rewrite 1 ? Rams industrial design system, "Less, but better"):** matte anodized surfaces in 4 luminance steps ? `chassis` `#0A0A0B` (camera body), `recessedWell` `#121214` (trays, tracks, segmented wells, drawers), `tactileKey` `#1C1C1F` (pressable tiles, active segments, cards), `opticalCanvas` `#000000` (strictly behind the viewfinder frame/photo) ? hierarchy by recess & fill, NEVER decorative white borders (hairlines capped at `white 7%`). ET66 semantic color discipline (one job per hue): `boneWhite` `#F2F1EC` primary labels/icons/shutter, `graphite` `#8A8A8E` secondary metadata/inactive labels, `dimGraphite` `#555559` ticks/dividers only, `signalAmber` `#E8821E` ONLY the active mechanical setting (selected stock/lens, focus lock reticle, active `M` state, Film mode accent, active Live Depth dot), `instrumentRed` `#D13B2E` ONLY destructive actions / critical errors ? never the still shutter. Strict 8 pt spacing scale (`4/8/12/16/24`), 16 pt horizontal margins, ?44 ? 44 pt touch targets, SF Pro medium/semibold for human labels and SF Mono `.monospacedDigit()` for every optical/exposure numeral. Darkroom/Gallery/Settings keep their legacy glass surfaces until UI Rewrites 2 & 3.
- **Portrait + Landscape:** `Info.plist` supports Portrait, Landscape Left, and Landscape Right. `CameraVideoRotation` maps the interface orientation to `AVCaptureConnection.videoRotationAngle` for both the preview layer and the photo output (upright previews and saved DNG/HEIF in every orientation).
- **Portrait Layout (all chrome resolved from pure `ViewfinderLayoutMetrics`, 16 pt side margins):**
  - **Single 44 pt Top Instrument Bar:** compact matte `[ Film | Normal ]` segmented switch inside a `recessedWell` capsule (`tactileKey` active thumb, `signalAmber` dot + text on Film, `boneWhite` on Normal) ? center tappable optical format key (`12MP ? 3:2` / `48MP ? 4:3`) opening a compact matte popover with two horizontal pill rows ? `RESOLUTION` (`12MP | 24MP | 48MP`) and `ASPECT` (`Native | 4:3 | 3:2 | 16:9 | 1.85:1 | 2.39:1 | 1:1`) ? ? 44 pt Flash (`bolt` / `bolt.slash` / `bolt.badge.a`) and Settings keys.
  - **Untouchable Optical Viewfinder Frame (`opticalCanvas`):** 12 pt matte recess into the chassis with zero border stroke; razor-thin corner framing ticks ONLY when a non-native aspect crop is active; tap-to-focus crisp hairline `signalAmber` reticle + compact `0.6 m` tabular readout ONLY while Live Depth is active, fading after lock. Overlays are tap-through so `LivePreviewUniforms.tapFocusMapping` hit-testing is untouched.
  - **Lower Camera Deck (2 rows in Auto `A`, + manual tray in `M`):**
    - Instrument strip ? LENS and FILM matte `tactileKey` tiles side by side (`Q 28 ? f/1.7` / `500T ? 2383`, subtle `signalAmber` active dot, 3-segment color-key bar on FILM). Tapping opens the bottom **Lens & Aperture Drawer** (`None` first, lens index cards with focal + aperture + concise name, aperture ruler, focal override, pipeline pills) or **Film Strip Drawer** (`None` first, 74 ? 92 pt Rams film index cards with 4 pt signature color-key bar, bold tabular stock code, quiet subtitle, 1.5 pt `signalAmber` active border, `Film Studio` entry).
    - Expandable Manual Exposure Tray (hidden in `A`): calm `recessedWell` tabular strip `ISO ? S ? EV ? WB ? AF` + live luminance histogram in the header + precision ruler for the selected parameter + reset/AUTO keys; anchored in `manualOverlayRect` so the optical frame never moves.
    - Shutter dock ? 48 pt rounded-square last-photo thumbnail (opens Gallery, 1 px `white 10%` inner rim) ? **72 pt Machined Shutter** (3 pt `boneWhite` outer ring + matte `boneWhite` disc, 1.5 pt `signalAmber` inner ring in Film mode, press scale + haptic, NO red circle) ? 44 pt mechanical `A/M` toggle (`signalAmber` in `M`) ? 44 pt quick Live Depth toggle (`signalAmber` dot when on, `graphite` when off, Off ? last selected engine with strict no-fallback readiness, opens Settings when not ready).
- **Landscape Layout:** the same single 44 pt top instrument bar + a 160 pt right thumb rail holding the LENS / FILM tiles, 72 pt machined shutter, and bottom row (48 pt thumbnail ? 44 pt `A/M` ? 44 pt Live Depth), with the optical frame fitted between the safe-area leading edge and the rail clearance (Dynamic Island + home indicator clear). Drawers and the manual tray live in the leading `panelRegion`.
- **Developer HUD:** engineering telemetry is OFF by default (`DeveloperHUDSetting`, `UserDefaults` key `cineglass.developerHUD.enabled`) so the optical frame is completely clean; Settings ? Advanced has one `Developer HUD` toggle ("Show frame timing and depth telemetry overlays") that reveals a compact monospace corner telemetry tag when enabled.
- **Composition overlay:** razor-thin corner framing ticks only for non-native aspect crops, optional rule-of-thirds grid, rangefinder brightline crop for digital zoom, and the crisp hairline `signalAmber` tap-to-focus reticle.
- **Unified Gallery Photo Mode & Model Installer (UI Rewrite 3):** the separate Darkroom modal screen is retired. The full-screen Rams Gallery (`CineGlassGalleryView`) owns two seamless states inside one container: **Grid Mode** (3-column contact sheet, 44 pt header, preserved scroll) and **Photo Mode** (`GalleryPhotoEditorView`): 44 pt top bar (Back to Grid, two-line monospaced optical readout, quiet Share/Delete, `Save` pill), untouchable `opticalCanvas` stage (zero telemetry pills/borders, transient hairline `signalAmber` reticle + distance fading ~1.5 s after settling, Depth Map view with `FAR — NEAR` legend + `BAND`, draggable Compare curtain), 40 pt quiet utility strip (Compare/Depth toggles, Developer-HUD-only telemetry or subtle computing indicator, baseline-only Reset), and an integrated bottom deck on `chassis` / `recessedWell` with typographic `Looks · Film · Lens · Depth · Tone` tabs (2 pt `signalAmber` underline), shared `FilmIndexCard` industrial index cards, matte lens/preset cards, and precision ruler sliders. `DarkroomState` remains the canonical non-destructive editing/render/export/vault owner (Stage 10C immutable `baseDepthMap`, `refreshDerivedDepthView`, Depth Pro 2 auto-unload, `Optical23`, `FilmV2`, `SpectralV3/V4`, `PhotoKitSaver` untouched) with an opening `EditBaseline` for Save highlight/Reset and a cancel-safe `resetForDismissal()` teardown (cancels tasks, bumps generations, drops buffers, unloads Depth Pro 2, purges idle caches). `ModelDownloadSheet` (Settings) uses canonical `ThemeTokens` (`chassis` / `recessedWell` / `tactileKey`, `boneWhite` / `graphite`, `signalAmber` active, `instrumentRed` strictly destructive, zero glass chrome / outer outlines): **Viewfinder**, **Darkroom & Export**, **Storage**, and collapsed **Advanced** (Compact Live Model installer, Manual Model Install, Active Model & FOV reinstall, `DepthRuntimeCard`, Debug Logs), with standardized 44 pt controls, the orphaned Live Performance Pill removed, and raw crash-breadcrumb diagnostics moved into `DebugLogsSheet`. Underneath it keeps the 1-tap Hugging Face installer for Apple Depth Pro 2 packages (51 MB `S` / 188 MB `B` / 891 MB `L` / 1.6 GB `H+`, Git LFS SHA-256 verified, `MLModel.compileModel`), the shared 91 MB FOV head, Files import and custom mirror URL as advanced options. **Photo Mode Share + `.cube` LUT export (Stage 11A):** when a film stock is active (`Film != None`), the top-bar Share button presents a compact Rams menu (`Share Photo`, `Export .cube LUT (Rec.709)`, `Export .cube LUT (Display P3)`, `Cancel`); exporting bakes the selected stock's explicit Stage 10E profile through the exact `SpectralFilmV3` point kernel (`spectralV3PointKernel`: deep-shadow damping → spectral matrix → process H&D curve → OKLab 6-sector hue/sat/split-tone + gamut-safe compression, with active negative EV, printer lights R/G/B, print contrast and saturation; spatial-only grain/halation/DIR excluded) on a compact 1089×33 lattice, serializes a strict R-fastest 33×33×33 Iridas `.cube` (`35,937` rows, 6-decimal finite `[0,1]` values, Rec.709/sRGB default or Display P3 target), writes a sanitized temporary file, shares it via `UIActivityViewController`, and removes the temp file on dismissal. `Film: None` shares the photo immediately with zero extra tap; Standard V2, Optical23, `Film: None` and `Lens: None` paths are untouched.
- **Live Viewfinder Parity & Pro Assists (Stage 12A):** when Film Engine is **Spectral V3/V4** and a film stock is active, the live viewfinder bakes a 33³ `rgba16Float` `.type3D` Display P3 LUT through `SpectralFilmV3Pipeline.evaluatePointLUT` (exact Stage 10E point kernel + active printer lights/contrast/EV/saturation), cached in a bounded 8-entry / ~2.3 MB LRU texture cache keyed by `(stockId, engine, lights/contrast signature)` and cleared on memory warning; the live shader samples with exact half-texel inset `(0.5 + rgb*32.0)/33.0` linear clamp-to-edge trilinear filtering and sRGB↔P3 matrices, keeping monochrome stocks strictly neutral `R == G == B`. Standard V2 / Film: None live paths stay unchanged. Preview-only single-pass Metal assists (all default OFF, persisted via `ViewfinderAssistSettings` in UserDefaults): **Highlight Zebras** (pre-LUT display luma ≥ 0.95, crisp 45° amber/dark diagonal hatching, static with Reduce Motion) and **Focus Peaking** (3×3 Sobel luma gradient, works in AF and MF, restrained amber blend, zero-cost bypass when off; never applied to captures/exports). **Horizon Level** is a lifecycle-gated CoreMotion `30 Hz` spirit level (`HorizonLevelMonitor` + pure `HorizonLevelTracker`) running only when `levelEnabled && shouldResumeCamera`, with Portrait 0° / Landscape ±90° gravity math, ±0.5° lock-in / ±1.2° unlock hysteresis, one light `UIImpactFeedbackGenerator(.light)` haptic per lock-in, >65° pitch fade-out, and a tap-through Rams `HorizonLevelOverlay` (split `boneWhite` 55% hairline + two ticks, rotating inner bar snapping to `signalAmber`). A compact `ASSISTS` row (`LEVEL` / `PEAK` / `ZEBRA`, 44 pt `tactileKey` toggles, `signalAmber` active) lives inside `FormatPopover` with matching Settings toggles; no extra top-bar icons. `NSMotionUsageDescription` is declared in both Info.plists.
- **Gallery Batch Actions, Smart Culling & Natural-Language Film Director (Stage 12B):** Grid Mode gains a quiet 44 pt `Select` mode (`Cancel`, `N Selected`, `Select All`, `Clear`) with `signalAmber` tile selection border/check badge and a matte `chassis` Mass Action Bar (`BEST` / `BATCH` / `EXPORT` / `SHARE` / `DELETE`). Batch Edit opens a compact Rams sheet to paste the in-memory `Copy Look` clipboard or pick a quick Film stock / signature Preset with selective `FILM` / `LENS` / `TONE` categories (default Film + Tone ON, Lens opt-in); `Copy Look` sits next to `Save Look` in Photo Mode Looks. Mass Export renders/exports selected photos serially to Photos with inline `Exporting x / y…` + Cancel; Share writes sanitized temp files, opens one `UIActivityViewController`, and deletes temp files on dismissal/disappear/cancel; Delete uses one batched `PHPhotoLibrary.performChanges` call + vault/thumbnail cleanup. `BatchRenderCoordinator` is the canonical serial batch owner (one photo at a time, single render pipeline, cache purge between photos, Depth Pro 2 loaded once for the batch when optical depth is required and unloaded once on completion/failure/cancellation, generation-safe `completed/total/failedCount` progress). `SmartCullEngine` is a zero-download native Vision Smart Best-Frame Picker (`CalculateImageAestheticsScoresRequest` iOS 18+, `VNDetectFaceCaptureQualityRequest`, Laplacian sharpness on ≤512 px thumbnails, deterministic rank + Top Picks keeper/rest strip, never auto-deletes). `LookDirectorEngine` adds `Describe Look` in Looks: an iOS 26 `SystemLanguageModel` `@Generable` backend plus an always-available deterministic `RuleBasedLookDirector` covering all 23 stocks and tone/lens modifiers, validated against real catalog IDs and slider bounds, applied live to `DarkroomState` (participates in EditBaseline / Reset / Save / Copy Look). Standard V2, Spectral V3/V4, Optical23, `Film: None`, `Lens: None` and the 27 `-O` optical tests remain untouched.

## 8. Memory (Jetsam), Licensing & Offline Resilience
- **Peak RAM Target:** `< 1.8 GB` on 6 GB iPhones during Full Cinema Export via sequential 3×3 `autoreleasepool {}` depth tiles, `MTLHeap` private texture aliasing, and `MemoryBudgetMonitor` (`os_proc_available_memory() < 1.2 GB` automatically steps down to 2×2 tiling and 256/192 gather samples).
- **Licensing Isolation:** `Depth Pro 2` (`depthpro2-s_w4.mlpackage`, 51 MB) is isolated behind `DepthEstimatorProtocol` (non-commercial research license for personal sideloaded builds; swappable to commercial models or native LiDAR/`AVDepthData`).
- **On-Demand Model Download:** Never commit 51 MB model weights to git. `ModelDownloader` defaults to a **1-tap direct Hugging Face install** (public tree JSON for `apple/DepthPro2-coreml` → every file under `depthpro2-s_w4.mlpackage/` streamed with byte-level progress → Git LFS SHA-256 check → `MLModel.compileModel` into **`Library/Application Support/CineGlass/Models/DepthPro2/`** — never `Library/Caches` or `tmp`, which iOS may purge under storage pressure), while keeping `.zip` URL mirrors and local Files import; `NativeDepthFallback` keeps the app 100% usable offline before download finishes. Stage 11A: the model root and every installed model directory/file are marked `isExcludedFromBackup = true` (no iCloud Backup bloat, durable local storage), and startup/storage init runs a safe idempotent one-time migration from legacy `Library/Caches` / `Application Support/Models/DepthPro2` locations without forcing a re-download (empty legacy folders cleaned up, existing destination files preserved and never overwritten, unmigrated children never deleted on I/O failure).

---

## 9. Windows-to-IPA Cloud Build Pipeline (`.github/workflows/build-unsigned-ipa.yml`)
- Trigger: `push` to `main` and `workflow_dispatch` on `macos-15`.
- Steps: `brew install xcodegen` → `xcodegen generate` → dynamically select available iPhone Simulator via `xcrun simctl list devices available` and run `xcodebuild test` → `xcodebuild archive -destination "generic/platform=iOS" -configuration Release CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO` → pack `Payload/CineGlass.app` into `CineGlass-unsigned.ipa` → upload artifact via `actions/upload-artifact@v4`.
- Sideload on Windows: `gh run download -n CineGlass-unsigned-ipa` → drag into **Sideloadly** (or **SideStore/AltServer**) → sign with free Apple ID → trust developer cert in iOS Settings.

---

## 10. 8-Stage Execution Roadmap & Exit Gates

| Stage | Scope | Exit Gate | Git Tag |
| :--- | :--- | :--- | :--- |
| **Stage 0** | Bootstrap, Skills, `project.yml`, `Info.plist`, Proof-of-Life App & Cloud `.ipa` CI | `macos-15` CI builds & passes Simulator tests; `CineGlass-unsigned.ipa` sideloads and launches on iPhone | `stage-0-bootstrap` |
| **Stage 1** | `CameraActor`, `FocalLengthMapper` (6 lenses), `ManualExposureController`, `AVCaptureVideoPreviewLayer`, ProRAW/Bayer RAW + `AVDepthData` | `FocalLengthMapperTests` pass (13–120mm); selecting any of the 6 lenses auto-zooms hardware accurately | `stage-1-camera` |
| **Stage 2** | Native HIG Viewfinder UI (`LensBarrelDial`, `ParameterControlStrip`, `ManualScrubberPopover`, `FrameGuideOverlay`, `ShutterActionBar`) | `apple-design-skill` audit passes with 0 P0/P1 findings (≥44pt targets, ≥4.5:1 contrast, SF Mono tabular) | `stage-2-viewfinder-ui` |
| **Stage 3** | Windows Python Golden Reference (`render_psf_chart.py`, `ref_film_v2.py`, `ref_optical_23.py`, `test_parity.py`) | `pytest` passes 100% locally on Windows; 6×6 Front & Rear PSF sheets + 1/40 size strip visually match reference charts | `stage-3-python-ref` |
| **Stage 4** | V2 Physical Film Engine in Metal (all 15 steps) + 4 Film Stock JSONs + `PhotoKitSaver` | Metal parity vs. Python reference (PSNR > 45 dB); real iPhone capture processes and saves to Photos with custom EXIF | `stage-4-film-v2` |
| **Stage 5** | `DepthPro2CoreMLEstimator` (Stages 1–5), `ModelDownloader`, `NativeDepthFallback`, Dual-Sign `RGBA16Float` 13×8 `PSFBaker` (Stage 7), `CoCAndTileBounds` (Stages 6, 8–9) | `DepthTilingMathTests` & `CoCAndPSFTests` pass ($\sum \text{PSF} = 1.0 \pm 10^{-4}$ per RGB channel); sequential tiling within RAM cap | `stage-5-depth-psf` |
| **Stage 6** | Full 23-Stage Optical Metal Renderer (Stages 10–23: Pull-Push, speculars, 4-layer occlusion, 448/384 radial gather, RL bokeh splat, MAP defringe, finishing, `MTLHeap`) | All `.metal` kernels compile cleanly; peak RAM < 1.8 GB on device; distinct chromatic front/rear bokeh across all 6 lenses | `stage-6-optical-23` |
| **Stage 7** | Functional Darkroom Re-Creation (`DarkroomSessionStore`, `PresetStore`, `DarkroomState`, `DarkroomEditorView`, `FilmLabSheet`, `CompareSplitView`, `RenderProgressHUD`), Apple `DepthPro2-coreml` runtime alignment (`res_854x480` + fresh `MLState` per pass), URL + local Files Model Installer | Full capture → Darkroom lens swap → retroactive tap-to-focus → export works offline; functional UI review gate passes | `stage-7-release` |
| **Stage 8** | **Full UI Redesign & Native iOS 26/27 Liquid Glass Polish** — bespoke visual restyling across Viewfinder, Darkroom and Onboarding; iOS 26/27 Liquid Glass materials, morphing transitions, typography and motion craft; final HIG / accessibility (VoiceOver, Dynamic Type, Reduce Motion) audit on physical iPhone | Visual redesign ships with zero deprecated APIs, 0 P0/P1 design findings on a 4-skill audit, smooth 120 Hz feel on device, CI green and unsigned IPA sideloaded | `stage-8-ui-redesign` |

---

## 11. Stage 9 Addendum — Real-Device Production Stack (9A → 9C)

> Stage 9 extends the original 8-stage specification. Authoritative details live in `ROADMAP.md`; this addendum records scope so PLAN.md never contradicts later work.

- **Stage 9A / 9A.1 / 9A.2** — Neutral CIRAWFilter P0 render fix, universal physical rear-lens discovery (`HardwareLensCatalog`), 4 capture & processing modes (Process Zero / Native Film / ProRAW Max / Apple Max), Depth Pro 2 production tiers (`.cpuAndGPU`, memory-safe resolutions, worker queue + watchdog, unload), camera startup/rotation stability, tracked `MTLHeap`, MAP-defringe colour hull + isotropic CoC clamp, framed portrait viewfinder.
- **Stage 9B (this stage)** — Chromagraph scene-linear Bayer RAW pipeline (`RAWCaptureManager`, `SceneLinearDecoder` ACEScg `.rgba16Float` + LRU 1280 px proxy cache, `FilmEditSidecar` persisted in `session.json`, `CubeLUTParser`, `FilmPipelineEngine` + `ChromagraphFilmShaders.metal` with Dual-Kawase halation, exact tetrahedral 3D LUT, pixel-locked grain, Display P3 10-bit HEIC export); additively extended Film V2 with the real-Metal 3-stage photochemical engine (`PhotochemicalEngine` + `PhotochemicalStages.metal`: structural MTF, C-41 orange mask, rebate-referenced scanner profiles, E-6 direct positive, B&W paper tone, negative inspection); 23 calibrated film stocks (4 legacy untouched + 19 in `Resources/FilmStocks/catalog/`) with `FilmStockSearchEngine` (Damerau-Levenshtein weighted search, facets, EV100/Kelvin recommender); 20 Surface & Stop patent lens prescriptions (`Resources/LensProfiles/patent/`, `OpticalPrescription`, `OpticalSurface`, `LensCharacterOverrides`) with `PatentCardinalMath` + 3D skew-ray `PatentRayTracePSFBaker` routed from `PSFBaker`; `HardwareFocalMatcher` physical camera/zoom selection wired into `CameraActor.selectCinemaLens`; 60 fps zero-copy Metal live viewfinder (`LiveFrameBroker` single `AVCaptureVideoDataOutput`, `LiveViewfinder.metal`, `LivePreviewRenderer`, `LiveMetalViewfinderView`) and `AspectCropper` working aspect crop. Exit gate: `macos-15` CI green with zero Swift/Metal warnings, real-Metal test suites for every new kernel, 32/32 Windows Python golden tests untouched, unsigned IPA sideloadable.
- **Stage 9C (Fast Camera Core)** — Strict **12MP default** across every lens and capture mode (the implicit Auto-48MP upgrade is removed; 24MP / 48MP activate only on explicit user selection). Upfront Camera → Photos Read/Write permission gate on launch (`permissions:ready camera=... photos=...`, Settings link for denied/restricted Camera). Fast startup: one off-main `beginConfiguration()` / `commitConfiguration()` pass with the non-deferred `AVCaptureVideoDataOutput`, iOS 26 manual deferred photo-output start (`photoOutput.isDeferredStartEnabled`, `session.automaticallyRunsDeferredStart = false`, `session.runDeferredStartWhenNeeded()` after the first Metal drawable presents via `addPresentedHandler`, plus a short fallback / early shutter trigger), responsive capture enabled when supported, and pre-warmed photo settings; cold-start milestones `camera:first-frame` and `camera:deferred-start-done`. Decoupled serial `CaptureJobQueue` (max concurrency 1): the shutter unlocks after spill + enqueue, RAW/HEIF/depth + metadata + `FramingGeometry` are written to a temp directory, jobs process FIFO through `MasterRenderCoordinator` → Photos, temp dirs are deleted on completion or failure, `activeJobCount` / `pendingCount` / `currentProgress` drive the thumbnail progress ring + pending badge, `beginBackgroundTask` lets in-flight captures finish saving, and `queue:enqueued` / `queue:start` / `queue:done` lifecycle logs are emitted. Single source of truth `FramingGeometry` (`Sendable`, `Equatable`, `Codable`) derives the normalized viewfinder/capture crop rect, upright output dimensions and rotation from `(sensorSize, deviceOrientation, lensCropZoom, aspectRatio)` and is wired into `LivePreviewUniforms`, `AspectCropper.captureCropGeometry` / `MasterRenderCoordinator`, and Darkroom's upright pre-framed opening preview (quick preview persisted as the session preview; `framing:capture viewfinderRect=... cropRect=... orientation=... dims=...` log). Stage 9C does **not** include Slice 9D UI items (floating A/M manual overlay, top-bar Format picker, 4-mode rename, PHAdjustmentData vault).
- **Slice 9D (implemented, awaiting device check)** — **Floating `A/M` manual exposure & focus overlay** (`AutoManualToggle` + `ManualExposureOverlay` / `ManualParameterRow` expanded above the shutter deck without moving the `FramingGeometry` viewfinder frame; `A` returns continuous AE/AWB/AF, `M` locks live values strictly clamped to the active `AVCaptureDevice.activeFormat` ISO / exposure-duration limits via `ManualExposureLimits`; lens switches re-clamp safely; `camera:manual-mode enabled=... iso=... shutter=... wb=... focus=...`). **Consolidated Top-Bar Format Picker** (`FormatPickerPill` + `CaptureFormatOption` / `CaptureFormatTransition`): one pill unifies HEIF / RAW / Linear RAW / ProRAW with 12 / 24 / 48MP, replaces the separate mode/resolution micro-pills and the retired bottom-deck RAW toggle, enforces the strict 12MP default across format / mode / lens / film stock / aspect changes and logs `format:clamped` when an explicit 24/48MP request is clamped. **4-mode rename & clean taxonomy**: canonical names Process Zero / Native Film / ProRAW Max / Apple Max with kebab-case persisted identifiers (`process-zero` / `native-film` / `proraw-max` / `apple-max`) and backward-compatible `Codable` decoding for legacy raw values, display names and saved sessions / manifests / vault metadata; Darkroom metadata pill + `DarkroomSessionRecord.captureMode` + logger `mode=` / `name=` fields. **Non-destructive `PHAdjustmentData` vault** (`CineGlassAdjustmentPayload` + `CineGlassAdjustmentCodec`, compact sorted-keys JSON < 64 KB, heavy RAW/depth sidecars referenced by `sessionID` in `DarkroomSessionStore`): new captures and Darkroom re-edits write rendered HEIC/JPEG through `PHContentEditingOutput` with adjustment data (native **Revert to Original**, no duplicate library entries on re-edit — the returned Photos asset `localIdentifier` is persisted on the Darkroom session record and carried through `DarkroomLaunch` so in-app capture → Darkroom exports update that same asset); opening a Photos asset inspects `PHAdjustmentData` (`canHandleAdjustmentData`) to restore lens / aperture / stock / mode / Film Lab / `FramingGeometry` and resolve vault sidecars, falling back cleanly to the Photos base image when sidecars were purged; `vault:save` / `vault:load` telemetry. Full framed C-41 Rangefinder viewfinder visual chrome remains a future visual slice.
- **Slice 9D-Fix-5 (implemented, awaiting device check)** — **Two clean user-facing modes** (`CameraMode`: `.film` / `.normal`; Film defaults to active Lens + Film Stock with RAW/DNG + Depth for Darkroom edits; Normal defaults to `Lens: None` + `Film: None` fast HEIF while still allowing any Lens or Film effect, resolution stays decoupled in the picker; legacy 4-mode identifiers decode cleanly into Film/Normal). **Explicit `None` bypass** in both Lens and Film pickers (Live View + Darkroom): `Lens: None` disables simulated bokeh, vignette, swirl and chromatic aberration (`applyOptical = false`, live depth bokeh off); `Film: None` disables film LUT/emulsion, grain and halation (`applyFilm = false`, clean neutral render). **Live View tap-to-focus** maps the tap through the exact shader framing pipeline to the AVFoundation normalized device point and live-depth UV, applies `.autoFocus`/`.autoExpose` with safe continuous fallbacks + subject-area change monitoring, samples the active live depth map to shift the live bokeh focus plane immediately, shows an amber reticle + distance readout, and logs `camera:tap-focus view=() device=() afSupported=… liveDepthM=…`. **3-column Photo Grid Gallery** (`CineGlassGalleryView`) opened from the last-photo thumbnail (`PHAsset.fetchAssets(with: .image)` + `PHCachingImageManager`, `All Photos | CineGlass` filter, CineGlass editable badges linked to `DarkroomSessionStore`, full-screen Edit in Darkroom / Share / Delete / Close); camera pauses with `camera:paused reason=gallery` and resumes only when both Gallery and Darkroom are dismissed.
