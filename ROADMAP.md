# ROADMAP.md — CineGlass 8-Stage Execution

Source of truth for scope and exit gates: `PLAN.md` §10. Update the checkboxes and the status table at the end of every stage. Tag each completed stage exactly as listed.

**Status legend:** ⬜ Not started · 🟡 In progress · ✅ Done (tagged)

## Progress overview

| Stage | Scope | Exit gate | Git tag | Status |
| :--- | :--- | :--- | :--- | :--- |
| **Stage 0** | Bootstrap, Skills, `project.yml`, `Info.plist`, Proof-of-Life App & Cloud `.ipa` CI | `macos-15` CI builds & passes Simulator tests; `CineGlass-unsigned.ipa` sideloads and launches on iPhone | `stage-0-bootstrap` | ✅ Done — CI run `51599342540` green, tagged |
| **Stage 1** | `CameraActor`, `FocalLengthMapper` (6 lenses), `ManualExposureController`, `AVCaptureVideoPreviewLayer`, ProRAW/Bayer RAW + `AVDepthData` | `FocalLengthMapperTests` pass (13–120mm); selecting any of the 6 lenses auto-zooms hardware accurately | `stage-1-camera` | ✅ Done — CI run `51605194159` green (tests + unsigned IPA), tagged; physical-device zoom check pending |
| **Stage 2** | Native HIG Viewfinder UI (`LensBarrelDial`, `ParameterControlStrip`, `ManualScrubberPopover`, `FrameGuideOverlay`, `ShutterActionBar`) | `apple-design-skill` audit passes with 0 P0/P1 findings (≥44pt targets, ≥4.5:1 contrast, SF Mono tabular) | `stage-2-viewfinder-ui` | ✅ Done — CI run `51616327418` green (35 tests incl. `ViewfinderGeometryTests`, zero Swift warnings, unsigned IPA), 4-skill UI audit 0 P0/P1, tagged; on-device feel check pending sideload |
| **Stage 3** | Windows Python Golden Reference (`render_psf_chart.py`, `ref_film_v2.py`, `ref_optical_23.py`, `test_parity.py`) | `pytest` passes 100% locally on Windows; 6×6 Front & Rear PSF sheets + 1/40 size strip visually match reference charts | `stage-3-python-ref` | ✅ Done — 32 pytest checks pass locally (~4.9 s); Front/Rear 6×6 PSF sheets + 1/40 strip, 4-stock film chart & 23-stage optical demo rendered and visually calibrated; golden vectors exported; tagged |
| **Stage 4** | V2 Physical Film Engine in Metal (all 15 steps) + 4 Film Stock JSONs + `PhotoKitSaver` | Metal parity vs. Python reference (PSNR > 45 dB); real iPhone capture processes and saves to Photos with custom EXIF | `stage-4-film-v2` | 🟡 In progress — all Stage 4 code + `FilmV2ColorMathTests` + Windows validation complete (133 Swift logic checks, 0 failures; 32 Python reference tests pass; `swiftc -parse` clean on 91 Swift files; float32 Metal-mirror simulation ≥ 120 dB PSNR on all 4 stocks and all stage fixtures); awaiting `macos-15` CI green run + physical iPhone capture check |
| **Stage 5** | `DepthPro2CoreMLEstimator` (Stages 1–5), `ModelDownloader`, `NativeDepthFallback`, Dual-Sign `RGBA16Float` 13×8 `PSFBaker` (Stage 7), `CoCAndTileBounds` (Stages 6, 8–9) | `DepthTilingMathTests` & `CoCAndPSFTests` pass (Σ PSF = 1.0 ± 1e-4 per RGB channel); sequential tiling within RAM cap | `stage-5-depth-psf` | ⬜ Not started |
| **Stage 6** | Full 23-Stage Optical Metal Renderer (Stages 10–23: Pull-Push, speculars, 4-layer occlusion, 448/384 radial gather, RL bokeh splat, MAP defringe, finishing, `MTLHeap`) | All `.metal` kernels compile cleanly; peak RAM < 1.8 GB on device; distinct chromatic front/rear bokeh across all 6 lenses | `stage-6-optical-23` | ⬜ Not started |
| **Stage 7** | Darkroom Re-Creation UI (`DarkroomEditorView`, `FilmLabSheet`, `CompareSplitView`, `RenderProgressHUD`, `ModelDownloadSheet`) & Final Release Polish | Full capture → Darkroom lens swap → retroactive tap-to-focus → export works offline; final HIG audit passes | `stage-7-release` | ⬜ Not started |

---

## Stage 0 — Bootstrap, Skills & Cloud `.ipa` Proof-of-Life

**Tag:** `stage-0-bootstrap`

- [x] Skills verified & wired: `apple-design-hig` (`dickwu/apple-design-skill`), `swiftui-pro` (`twostraws/SwiftUI-Agent-Skill`), Emil Kowalski native craft allowlist, `.agents/skills/camera-avfoundation/SKILL.md`
- [x] Governance files: `AGENTS.md`, `ROADMAP.md`, `.gitignore`, `PLAN.md` copied to repo root
- [x] `project.yml` (XcodeGen): `CineGlass` app target (iOS 18.0, Swift 6.0, iPhone-only, `MTL_FAST_MATH`, `com.cineglass.app`, `0.1.0` / `1`) + `CineGlassTests` (`bundle.unit-test`) + shared `CineGlass` scheme
- [x] `App/Info.plist`: camera + photo library usage strings, `ITSAppUsesNonExemptEncryption = false`, portrait-only, clean `UILaunchScreen` (Matte Obsidian)
- [x] `App/Assets.xcassets`: `AppIcon.appiconset` (1024 px icon), `AccentColor` (`#F5A623` Tungsten Amber), `LaunchBackground` (`#09090B` Matte Obsidian)
- [x] `App/CineGlassApp.swift` + `CineGlassBootstrapInfo` + Matte Obsidian Stage 0 screen (optical title, `STAGE 0 · READY` pill, live Metal GPU / RAM / iOS telemetry card in SF Mono tabular digits)
- [x] `Tests/CineGlassTests/CineGlassSmokeTests.swift`
- [x] `.gitkeep` placeholders: `Sources/Camera`, `Sources/Models`, `Sources/Depth`, `Sources/OpticalEngine/Shaders`, `Sources/FilmEngine/Shaders`, `Sources/Pipeline`, `Sources/Storage`, `Resources/LensProfiles`, `Resources/FilmStocks`, `Tests/PythonReference`
- [x] `.github/workflows/build-unsigned-ipa.yml`: `push` to `main` + `workflow_dispatch`, `macos-15`, XcodeGen, dynamic newest iPhone Simulator, `xcodebuild test`, unsigned ARM64 Release archive, `Payload` → `CineGlass-unsigned.ipa`, `upload-artifact@v4`
- [x] Local Windows validation: `project.yml` (YAML), workflow (YAML), `App/Info.plist` (plistlib), all `Contents.json` (json) parse with zero errors
- [x] GitHub Actions `build-unsigned-ipa.yml` green on `macos-15` (run `51599342540`: Simulator tests passed, archive built, IPA packaged)
- [ ] `CineGlass-unsigned.ipa` artifact downloaded from the green run
- [ ] Sideloaded on iPhone (Sideloadly / SideStore) and launches to the Stage 0 screen
- [x] Tag `stage-0-bootstrap`

---

## Stage 1 — Camera Engine & Auto-Focal Hardware Mapping

**Tag:** `stage-1-camera`

- [x] `Sources/Models/LensProfile.swift` (`Sendable`, `Codable`, `Identifiable`, `Hashable`) + `LensProfileLoader` (sorted by `equivalentFocalLength35mm`, bundle lookup at root + `LensProfiles/` fallback)
- [x] 6 calibrated lens JSON profiles in `Resources/LensProfiles/`: `leica_q_28_f17`, `hc_50_f35`, `leica_q3_43_f2`, `hc_80_f28`, `batis_85_f18`, `hc_150_f32` (bundled via `project.yml` `Resources` → resources phase)
- [x] `Sources/Models/CaptureMetadata.swift` (`CaptureMetadata`, `CapturedFramePayload`), `Sources/Models/CameraControlState.swift`, `Sources/Models/DepthMapArchive.swift`
- [x] `Sources/Camera/FocalLengthMapper.swift`: `HardwareCameraGeometry` (+ `geometry(for:)` real-device inspection), `FocalMappingResult`, exact forward/reverse mapping with optical ceiling + `digitalCropFactor` / rangefinder crop
- [x] `Sources/Camera/CameraError.swift`, `CameraTelemetry.swift`, `PreviewSessionBox.swift`, `ManualExposureController.swift` (ramp 8.0 / instant zoom, AE + EV bias, custom shutter+ISO, AF/tap-to-focus, locked focus, auto/manual WB gains, EV100)
- [x] `Sources/Camera/CapturePipeline.swift` + `PhotoCaptureDelegate.swift` (ProRAW → Bayer RAW fallback, HEIF/JPEG companion, `AVDepthData` → `DepthMapArchive`, continuation resumed with Sendable data only)
- [x] `Sources/Camera/CameraActor.swift` (non-MainActor serial actor owning `AVCaptureSession`, device discovery triple → dual-wide → dual → wide, `.cameraUnavailable` on Simulator, full async API + telemetry snapshot)
- [x] `Sources/Camera/PreviewLayerView.swift` + `PreviewViewRepresentable.swift` (`AVCaptureVideoPreviewLayer`, `.resizeAspectFill`, tap-to-focus conversion, pinch-to-zoom → manual focal)
- [x] `App/AppState.swift` (`@Observable @MainActor`), `App/CaptureSummary.swift`, `App/StageOneCameraHarnessView.swift` + `StageOneTelemetryBar.swift` + `StageOneControlStrip.swift`; `App/CineGlassApp.swift` root switched to the Stage 1 harness (Stage 0 smoke tests retained)
- [x] `Tests/CineGlassTests/LensProfileDecodingTests.swift`, `FocalLengthMapperTests.swift`, `ManualExposureMathTests.swift`
- [x] Local Windows validation: 6 lens JSON + `project.yml` + math parity + Swift static audit passed; `swiftc -parse` clean on all 29 Swift files; platform-independent Swift logic compiled and self-checked with Swift 6.4 on Windows
- [x] GitHub Actions `build-unsigned-ipa.yml` green on `macos-15` (run `51605194159`: Stage 0 smoke + Stage 1 tests passed, unsigned IPA rebuilt)
- [ ] Physical iPhone: selecting any of the 6 lenses auto-zooms hardware accurately; test shutter captures DNG + HEIF + depth
- [x] Tag `stage-1-camera`

---

## Stage 2 — Native HIG Viewfinder UI

**Tag:** `stage-2-viewfinder-ui`

- [x] `ThemeTokens` (Obsidian / Optical White / Secondary Ink / Tungsten Amber, top & bottom scrims, spacing, radii, SF Mono `.monospacedDigit()` helpers), `GlassModifiers` (`CineGlassSurface`, `.cineGlassPill(isActive:)`, `.cineGlassDeck()`; iOS 26 Liquid Glass behind `#if compiler(>=6.2)` + `@available(iOS 26.0, *)`, iOS 18 `.ultraThinMaterial` + dark tint + 1 px `white.opacity(0.14)` hairline + Tungsten Amber active border), `HapticsEngine` (`@MainActor` CoreHaptics with UIKit fallback, `.lensDetent` / `.manualTick` / `.shutterPress` / `.resetAuto`, background/foreground restart)
- [x] `CameraRootView` (replaces `StageOneCameraHarnessView` as root; `StageZeroLaunchView` intact), `TopStatusBarView` + subviews (lens engraving, `MF`/`FF` tag, AUTO/MAN focal badge, RAW/DEPTH capability pills, frame-guide ratio menu), `FrameGuideOverlay` (+ `FrameGuideGeometry`, rangefinder brightline crop, rule-of-thirds, dual-stroke guides, animated tap-to-focus reticle, auto-zoom toast, Simulator Matte Obsidian fallback + permission/error states)
- [x] `LensBarrelDial` (+ `LensDialStationView`), `ParameterControlStrip` (+ `ParameterPillView`), `ManualScrubberPopover` (+ `PrecisionRulerScrubber`, header, reset button), `ShutterActionBar` (+ thumbnail button, mechanical `ShutterButton`, progress ring, quick Reset-All / Grid, film stock quick badge, `CaptureInspectorSheet` placeholder)
- [x] `AppState` updated (`activePopover`, `selectedFrameGuide`, `showsRuleOfThirds`, `focusReticle`, token-safe `autoZoomToast`, `selectedFilmStock`, last thumbnail data, generation-safe lens switches; forwards aperture / shutter / ISO / WB / focal to `CameraActor`); additive `CameraActor.setManualAperture(_:)` and `PreviewViewRepresentable.onTapToFocusAtPoint`
- [x] `Tests/CineGlassTests/ViewfinderGeometryTests.swift`: frame-guide rects (4:3, 3:2, 1.85:1, 2.39:1 in iPhone SE / 16 Pro / Pro Max), rangefinder crop scaling (1.0 / 1.5 / 2.0), `CameraControlState` Auto ↔ Manual transitions, parameter scales & dial labels
- [x] Local Windows validation: `swiftc -parse` clean on all 80 Swift files; Swift 6.4 logic harness on real `FrameGuideGeometry`, `CameraControlState`, `FocalLengthMapper`, `LensProfile` (+ 6 JSON profiles), `ParameterScale`, `FilmStockOption` → **130 checks, 0 failures**; `project.yml` / workflow / `Info.plist` / asset JSON parse OK
- [x] Local multi-skill UI audit pass (static, pre-CI):
  - `apple-design-hig`: 0 P0/P1 — all interactive controls ≥ 44 × 44 pt; text contrast computed from sRGB over a worst-case pure-white feed: top HUD ≥ 12.9:1 white / ≥ 6.9:1 amber / ≥ 5.8:1 secondary, bottom deck ≥ 13.5:1 white / ≥ 7.2:1 amber / ≥ 6.1:1 secondary; floating glass fallback tint 0.80 guarantees ≥ 5.5:1 amber / ≥ 4.6:1 secondary even over pure white; Liquid Glass guarded; safe areas + thumb deck
  - `swiftui-pro`: 0 P0/P1 — `@Observable` only, private `@State`, zero deprecated APIs, `@Observable` env not required; VoiceOver labels/values/hints/adjustable actions on every control + focus-lock announcement
  - `review-animations` / `interrupt-ui`: 0 P0/P1 — springs retarget from live presentation values (dial + scrubber read live geometry), no `scale(0)`, no `ease-in`, popover anchored bottom, toasts stay mounted across rapid switches, Reduce Motion swaps motion for opacity/ease-out
  - `break-ui`: 0 P0/P1 — zero-lens state, long engravings, extreme parameter values, missing telemetry/thumbnail, rapid lens switching, 375 pt width, AX text sizes, Simulator no-camera & denied-permission paths handled
- [x] GitHub Actions `build-unsigned-ipa.yml` green on `macos-15` with Stage 2 UI + `ViewfinderGeometryTests` (run `51615787743`: 35 tests passed incl. `ViewfinderGeometryTests`, Xcode 16.4 compile of all SwiftUI views; final run `51616327418`: 35 tests passed, **0 Swift warnings**, unsigned IPA rebuilt & uploaded)
- [ ] Simulator + physical iPhone visual/feel check (dial momentum, popover interruption, reticle, capture inspector) — pending sideload of run `51616327418` (`build/ipa-stage2/CineGlass-unsigned.ipa`)
- [x] **Exit gate:** `apple-design-skill` audit passes with 0 P0/P1 findings (≥ 44 pt targets, ≥ 4.5:1 contrast, SF Mono tabular) — static 4-skill audit (see above) + CI green; contrast computed from sRGB tokens
- [x] Tag `stage-2-viewfinder-ui`

---

## Stage 3 — Windows Python Golden Reference

**Tag:** `stage-3-python-ref`

- [x] `Tests/PythonReference/requirements.txt` (numpy / scipy / pillow / pytest; verified in Windows Python 3.10.11: numpy 2.2.6, scipy 1.15.3, pillow 12.3.0, pytest 9.2.0; `.venv/` + `venv/` added to `.gitignore`)
- [x] `Resources/FilmStocks/`: `vision3_500t_2383.json`, `vision3_250d_2383.json`, `vision3_500t_3513.json`, `archival_faded_print.json` — single-source-of-truth V2 schema (balanceKelvin, cat16DegreeFactor, sensor clip, halation, logistic negativeCurve γ=0.60, dirCoupler, sqrt(D) grain, negativeFade, printStock 2383/3513, printFade, viewing, perceptual Hunt, export dye matrix/highlight desat, timing)
- [x] `Tests/PythonReference/render_psf_chart.py` — dual-sign chromatic RGB PSF model (R 656 / G 587 / B 486 nm): independent front/rear pupils with flipped baffle occlusion (superellipse / polygon facets / crescent carve), LoCA radial dispersion + lateral CA, Seidel spherical aberration / coma (Q 28 jellyfish, Q3 43 feathered lower glow) / astigmatism, aperture stop-down coupling, 13×8 RGBA atlas baker, strict per-channel energy sum = 1.0, Stage 8 signed CoC + 1/40 magnification strip
- [x] `Resources/LensProfiles/*.json`: additive `psfShape` tuning blocks added (existing `opticalPSF` / `finishing` keys untouched); verified with Windows Swift 6.4 `swiftc` compiling the real `Sources/Models/LensProfile.swift` → all 6 JSONs decode + Codable round-trip (`SWIFT_LENS_DECODE_OK 6/6`)
- [x] `Tests/PythonReference/ref_optical_23.py` — full 23-stage golden reference (Huber IRLS, raised-cosine blend, HF contour fusion, focus median, dual atlases, 5×5 guided inverse depth, signed CoC, 16×16 tile bounds, structure-tensor Pull-Push/line tracing, specular extract, RL deconvolution, 4-layer histogram split, radial-rotated gather 448/384 via mip pyramid, RGB bokeh splats, MAP defringe, vignette/tint/glare/Brown-Conrady LUT bicubic warp) + `build/stage3_charts/optical_23_demo.png`
- [x] `Tests/PythonReference/ref_film_v2.py` — all 15 Film V2 steps in float64 (fp32-ported) + Light Analysis / Lab Timing / manual overrides + `build/stage3_charts/film_v2_stocks_chart.png`
- [x] `Tests/PythonReference/export_golden_vectors.py` → `Tests/PythonReference/golden_vectors/golden_parity_v1.json` (338.7 KB): deterministic Film V2 stage fixtures + 4 full grain-disabled stock fixtures + grain reference, Stage 8 CoC tables across 6 lenses, 1/40 center bokeh ordering, canonical 49×49 PSF radial/axis profiles + moments, aperture stop-down diagnostics, Huber IRLS fixture
- [x] `Tests/PythonReference/test_parity.py` — 32 tests covering schema/bounds, PSF energy (6×6×2), 1/40 ordering, LoCA sign flip & Q3 APO, stop-down coupling, atlas/gather, Huber IRLS (+15% outliers), raised-cosine seam, contour fusion, guided refine, Pull-Push vs isotropic on diagonal line (MSE 0.0014 vs 0.028), RL sharpening, MAP defringe, speculars/splat, 4-layer partition, vignette/glare/LUT, full pipeline finiteness + determinism, Film V2 invariants (CAT16, γ=0.60 slope, √D grain + midtone print-grain peak, 2383/3513 monotonic, print fade, Hunt, 4 stocks distinct/overrides), golden vector freshness & live parity, chart smoke tests
- [x] 6×6 Front & Rear PSF sheets + 1/40 size strip rendered and visually matched against reference charts (`build/stage3_charts/front_bokeh_chart.png` 1730×1742, `rear_bokeh_chart.png` 1730×1882, 1/40 strip ratios 1.00 / 1.17 / 1.53 / 2.13 / 3.30 / 3.35 in HC 50 < Q 28 < Q3 43 < HC 80 < HC 150 < Batis 85 order)
- [x] **Exit gate:** `python -m pytest -v Tests/PythonReference/` → **32 passed in 4.94 s** (100% locally on Windows); demo scripts exit 0 and write all charts (`build/` gitignored)
- [x] Tag `stage-3-python-ref`

---

## Stage 4 — V2 Physical Film Engine in Metal

**Tag:** `stage-4-film-v2`

- [x] `Sources/Models/FilmStockProfile.swift` (`Sendable`, `Codable`, `Identifiable`, `Hashable`, exact Stage 3 schema: sensor, halation, logistic `negativeCurve` γ=0.60, `dirCoupler` 3×3, `grain` σ∝√D, `negativeFade`, `printStock` 2383/3513, `printFade`, `viewing`, `perceptual`, `export`, `timing`) + `FilmStockLoader` (deterministic roster order, 1:1 `FilmStockOption` mapping, bundle root + `FilmStocks/` fallback)
- [x] `Sources/Models/LabTimingOverrides.swift` (negative EV, R/G/B printer lights 0–50, print contrast, saturation, halation/grain scale, grain toggle + seed, negative/print fade overrides, scene Kelvin + chromaticity overrides) + `FilmExifTag.swift`
- [x] `Resources/FilmStocks/` 4 JSONs bundled into `CineGlass` via `project.yml` `Resources` resources phase; `Tests/PythonReference/golden_vectors/golden_parity_v1.json` bundled into `CineGlassTests` ONLY (never the app/.ipa)
- [x] `Sources/FilmEngine/Shaders/FilmCommon.h` (16-byte-aligned shared Metal uniform structs, inline sRGB↔XYZ/Oklab/CCT/illuminant math, PCG+Box-Muller grain PRNG) + `Sources/FilmEngine/FilmShaderUniforms.swift` mirrors (23 structs byte-identical in field order; `MemoryLayout` verified)
- [x] `RawDemosaic.swift` (neutral `CIRAWFilter` ProRAW/Bayer → `rgba16Float` linear sRGB; CGImageSource fallback → inverse sRGB EOTF + rational shoulder inversion → `rgba32Float`)
- [x] `LightAnalyzer.swift` + `Shaders/LightAnalysisReduce.metal` (GPU reduction: EV100, `L_A`, log-average key, backlight/high-key/specular ratios, 7-zone weights, saturation-weighted gray-world illuminant xy + exact 4-pass radix median)
- [x] `LabTimingEngine.swift` (auto negative EV from 7-class key, auto R/G/B printer lights from negative-density means, contrast/saturation, manual overrides, fp64 CAT16 matrix + profile→uniform builders)
- [x] `Shaders/CAT16AndExposure.metal` (Steps 4–5: CAT16 matrix with incomplete adaptation D, clip neutralization, virtual exposure + rational clip extension)
- [x] `Shaders/Halation.metal` (Step 6: scene-linear red/orange halation, frame-ratio scaled wide/core separable Gaussian PSF)
- [x] `Shaders/NegativeDIRGrain.metal` (Steps 7–10: γ=0.60 H&D curves, DIR edge adjacency + density-dependent 3×3 interlayer matrix, sqrt(D) negative-space clumped deterministic grain, negative fade + printer-light stats reduction)
- [x] `Shaders/PrintAndViewing.metal` (Steps 11–13: Kodak 2383 / Fuji 3513 curves + printer lights → T=10^-D, cyan-first print dye fade, surround gamma + projection flare + black tighten)
- [x] `Shaders/PerceptualExport.metal` (Steps 14–15: Oklab Hunt dark-chroma attenuation, dye matrix + highlight desat, sRGB OETF `rgba16Float` output)
- [x] `FilmPipeline.swift` + `FilmTexturePool.swift` (non-`MainActor` Metal actor, reusable/aliased transient texture pool, `autoreleasepool` 12MP safety, `withCheckedThrowingContinuation` around `addCompletedHandler`, zero GCD; `render(linearTexture:stock:metadata:overrides:)` + `render(payload:stock:overrides:)` + stage parity entry points)
- [x] `Sources/Storage/PhotoKitSaver.swift` (add-only Photos auth, 10-bit HEIC attempt → 8-bit HEIC → JPEG fallback, `PHAssetCreationRequest` resource save, typed `PhotoKitSaveError`; custom EXIF: `ExifLensModel`, `ExifFocalLenIn35mmFilm`, `FNumber`, `ExposureTime`, `ISOSpeedRatings`, `TIFFSoftware == "CineGlass"`, JSON `ExifUserComment` with `lensId`, `filmStockId`, `printStock`, `printerLightsRGB`, `pipeline: "FilmV2"`)
- [x] Capture wiring: `AppState` loads the 4 real profiles via `FilmStockLoader`, captures → Film V2 render off-MainActor with active manual WB/EV state → updates `lastThumbnailData` + `CaptureSummary` (stock badge, print curve, render ms, PhotoKit status) → saves via `PhotoKitSaver`; permission-denied/failure shows non-blocking toast while preserving the film render preview; `CaptureInspectorSheet` adds Film V2 telemetry card (Stock, Print curve, Printer lights, Render ms, Saved to Photos badge)
- [x] `Tests/CineGlassTests/FilmV2ColorMathTests.swift` (stock JSON decode + 1:1 `FilmStockOption` map; `MemoryLayout` ABI; CAT16 + virtual exposure + halation + negative/DIR + 2383/3513 + print fade + viewing + Hunt + dye export fixtures; all 4 deterministic stock renders PSNR > 45 dB; grain σ∝√D + midtone print-grain peak; PhotoKit EXIF HEIC/JPEG round-trip)
- [x] Local Windows validation: all 4 `Resources/FilmStocks/*.json` + `project.yml`/workflow/plist/assets parse cleanly; `swiftc -parse` clean on 91 Swift files; Swift 6.4 logic harness on `FilmStockProfile`/`LabTimingOverrides`/`LabTimingEngine`/`LightAnalyzer`/`FilmShaderUniforms` → **133 checks, 0 failures** (CAT16 matrix max err 5.4e-8); Python reference suite **32 passed**; Metal static audit 32/32 kernel names ↔ Swift, 23/23 struct mirrors, balanced braces; float32 kernel-mirror simulation PSNR 122–137 dB on all fixtures & 4 full stocks
- [x] Static 4-lens UI review of changed view code (`CaptureInspectorSheet` Film V2 card, `AppState` save toast): 0 P0/P1 — all text contrast ≥ 7.7:1 (`secondaryInk` on `obsidianElevated` 7.72:1, amber 9.22:1, white 17.16:1; badges ≥ 8.0:1); no new touch targets (existing Done button / sheet detents retained); Dynamic Type header stacks vertically at accessibility sizes, values wrap without truncation, SF Mono `.monospacedDigit()` on every stock/print/ms/lights value; VoiceOver labels/values on badge, `@Observable` only, zero deprecated APIs, toast transitions respect Reduce Motion via existing `CameraRootView` path
- [ ] **Exit gate:** Metal parity vs. Python reference (PSNR > 45 dB) on `macos-15` CI + real iPhone capture processes and saves to Photos with custom EXIF (CI run pending; physical-device verification pending sideload)
- [ ] Tag `stage-4-film-v2` (after CI green + exit gate evidence)

---

## Stage 5 — Depth Pipeline, Model Downloader & Dual-Sign PSF Baker

**Tag:** `stage-5-depth-psf`

- [ ] `DepthEstimatorProtocol`, `DepthPro2CoreMLEstimator` (Stages 1–5), `TiledDepthFusion`, `NativeDepthFallback`, `ModelDownloader`
- [ ] `PSFBaker` + `PSFBaker.metal` (Dual-Sign `RGBA16Float` 13×8 atlases, Stage 7), `CoCAndTileBounds.metal` (Stages 6, 8–9)
- [ ] 6 lens profile JSONs in `Resources/LensProfiles/`
- [ ] `DepthTilingMathTests`, `CoCAndPSFTests`, `LensProfileDecodingTests`
- [ ] **Exit gate:** `DepthTilingMathTests` & `CoCAndPSFTests` pass (Σ PSF = 1.0 ± 1e-4 per RGB channel); sequential tiling within RAM cap
- [ ] Tag `stage-5-depth-psf`

---

## Stage 6 — Full 23-Stage Optical Metal Renderer

**Tag:** `stage-6-optical-23`

- [ ] `OpticalPipeline` (`MTLHeap` aliasing + memory tiering), `DistortionLUTGenerator`
- [ ] `PullPushInpaint.metal`, `SpecularExtract.metal`, `OcclusionLayers.metal`, `PSFGather.metal` (448 bg / 384 fg), `BokehSplatRL.metal`, `MAPDefringe.metal`, `LensFinishing.metal`
- [ ] `MasterRenderCoordinator`, `MemoryBudgetMonitor`
- [ ] **Exit gate:** all `.metal` kernels compile cleanly; peak RAM < 1.8 GB on device; distinct chromatic front/rear bokeh across all 6 lenses
- [ ] Tag `stage-6-optical-23`

---

## Stage 7 — Darkroom Re-Creation UI & Release Polish

**Tag:** `stage-7-release`

- [ ] `DarkroomEditorView` (PhotoKit import, lens swap, retroactive tap-to-focus), `FilmLabSheet`, `CompareSplitView`, `RenderProgressHUD`, `ModelDownloadSheet`
- [ ] `DarkroomSessionStore`, `PresetStore`
- [ ] **UI review gate:** `swiftui-pro` + `apple-design-hig` + `review-animations` + `break-ui` — zero P0/P1 findings
- [ ] **Exit gate:** full capture → Darkroom lens swap → retroactive tap-to-focus → export works offline; final HIG audit passes
- [ ] Tag `stage-7-release`
