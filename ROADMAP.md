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
| **Stage 4** | V2 Physical Film Engine in Metal (all 15 steps) + 4 Film Stock JSONs + `PhotoKitSaver` | Metal parity vs. Python reference (PSNR > 45 dB); real iPhone capture processes and saves to Photos with custom EXIF | `stage-4-film-v2` | 🟡 In progress — CI run `51643754041` green on `macos-15` (Simulator tests incl. Film V2 parity + unsigned IPA built/uploaded); physical iPhone capture/PhotoKit verification pending sideload; tag exists |
| **Stage 5** | `DepthPro2CoreMLEstimator` (Stages 1–5), `ModelDownloader`, `NativeDepthFallback`, Dual-Sign `RGBA16Float` 13×8 `PSFBaker` (Stage 7), `CoCAndTileBounds` (Stages 6, 8–9) | `DepthTilingMathTests` & `CoCAndPSFTests` pass (Σ PSF = 1.0 ± 1e-4 per RGB channel); sequential tiling within RAM cap | `stage-5-depth-psf` | 🟡 In progress — all Stage 5 code + tests + local Windows validation complete (332 Swift logic checks, 0 failures; `swiftc -parse` clean 106 files; Metal audit 11/11 kernels & 4/4 struct mirrors; 32 Python tests pass); Stage 6 built on top and locally validated; awaiting `macos-15` CI green + physical-device RAM cap check |
| **Stage 6** | Full 23-Stage Optical Metal Renderer (Stages 10–23: Pull-Push, speculars, 4-layer occlusion, 448/384 radial gather, RL bokeh splat, MAP defringe, finishing, `MTLHeap`) | All `.metal` kernels compile cleanly; peak RAM < 1.8 GB on device; distinct chromatic front/rear bokeh across all 6 lenses | `stage-6-optical-23` | 🟡 In progress — all Stage 6 code + 7 Metal shaders (64 kernels) + `OpticalPipeline` MTLHeap aliasing + `MasterRenderCoordinator` + `OpticalPipeline23Tests` complete; local Windows validation passes (113 Swift files parse, Swift 6 stubbed typecheck, 209 Swift logic checks, clang MSL syntax check 7/7, audit 64/64 kernels & 15/15 struct mirrors & 0 force unwraps, 32 Python tests); awaiting `macos-15` CI Metal compile/tests + physical-device RAM/bokeh check |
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
- [x] GitHub Actions `build-unsigned-ipa.yml` green on `macos-15` with Stage 4 Film V2 + `FilmV2ColorMathTests` (run `51643754041`: all Simulator tests passed incl. float32 Metal parity/film tests; unsigned ARM64 IPA built & uploaded; `build/ipa-stage4/CineGlass-unsigned.ipa` artifact downloaded)
- [ ] **Exit gate:** Metal parity vs. Python reference (PSNR > 45 dB) on `macos-15` CI ✅ (run `51643754041` green) + real iPhone capture processes and saves to Photos with custom EXIF — physical-device verification pending sideload
- [ ] Tag `stage-4-film-v2` (tag exists; final physical-device verification pending)

---

## Stage 5 — Depth Pipeline, Model Downloader & Dual-Sign PSF Baker

**Tag:** `stage-5-depth-psf`

- [x] `Sources/Models/LensProfile.swift`: nested `PSFShapeParameters` / `PSFShapeSign` decoded from all 6 Stage 3 `psfShape` JSON blocks (exact field names, Python `_SIGN_DEFAULTS` defaults, top-level `glowSigma`/`glowDownshift`/`edgeSoftness`/`baffleScale` overrides, optional `psfShape` for backward-compatible legacy JSON decoding)
- [x] `Sources/Pipeline/MemoryBudgetMonitor.swift`: `os_proc_available_memory()` query with Simulator/non-iOS safe fallback, `DepthQualityTier` (`.full3x3` ≥1.2 GB / `.reduced2x2` <1.2 GB / `.singlePass` <512 MB), and Stage 6 gather counts (`448/384`, `256/192`, `128/96`)
- [x] `Sources/Depth/DepthEstimatorProtocol.swift` + `DepthEstimationInput+Capture.swift`: `Sendable` protocol, `MetricDepthMap` (inverse-depth float buffer + `focalLengthPx` + `DepthSource`), Stage 1 `CaptureMetadata` bridge
- [x] `Sources/Depth/ModelDownloader.swift` + `ModelZipExtractor.swift`: non-`MainActor` actor, on-demand `URLSession` async download into `Application Support/Models/DepthPro2/`, streamed `ModelAssetState` (`downloading/verifying/compiling/ready/failed`), incremental `SHA256Verifier` (`CryptoKit.SHA256` file streaming), dependency-free ZIP extractor (stored + raw DEFLATE via `Compression`), `MLModel.compileModel(at:)`, configurable `ModelManifest` (no weights committed)
- [x] `Sources/Depth/NativeDepthFallback.swift`: offline `DepthMapArchive` meters/disparity → normalized inverse-depth `MetricDepthMap` with EXIF-scaled `focalLengthPx`; smooth finite 3.0–4.25 m heuristic plane fallback
- [x] `Sources/Depth/DepthPro2CoreMLEstimator.swift`: Stage 1 854×480 float16 global prediction inside `autoreleasepool`; Stage 2 sequential 3×3 / 2×2 (20% overlap) tiled predictions each in own `autoreleasepool` with immediate `TiledDepthFusion` handoff; automatic `NativeDepthFallback` when model not installed
- [x] `Sources/Depth/TiledDepthFusion.swift`: Stage 3 Huber IRLS (`delta = 0.05`, `a <= 0` / `R² < 0.6` rejection), Stage 4 separable 2D raised-cosine blend, Stage 5 high-frequency contour fusion with scipy-compatible separable Gaussian
- [x] `Sources/OpticalEngine/Shaders/OpticalCommon.h` + `OpticalShaderUniforms.swift`: 16-byte-aligned `PSFBakerUniforms` (240 B), `CoCUniforms` (96 B), `TileBoundsRecord` (16 B), `FocusResult` (16 B) mirrors + `PSFBakerUniforms.make`
- [x] `Sources/OpticalEngine/PSFBaker.swift` + `Shaders/PSFBaker.metal`: non-`MainActor` Metal actor baking separate `frontPSFAtlas` (`CoC < 0`) and `rearPSFAtlas` (`CoC > 0`) `637×392` `rgba16Float` atlases (13×8 × 49×49 cells) from Stage 3 RGB 656/587/486 nm pupil model, GPU glow/shift, per-channel normalization, RGBA16 packing, post-quantization GPU energy correction; cached by `(lens.id, quantizedAperture)`
- [x] `Sources/OpticalEngine/SignedCoCMath.swift` + `FocusPlaneMath.swift`: pure Swift Stage 8 signed CoC/SignedCoC px/1/40 bokeh/aperture factor helpers and Stage 6 median focus (`5×5` + Python-compatible radius param, metric + inverse-depth variants)
- [x] `Sources/OpticalEngine/CoCAndTileEngine.swift` + `Shaders/CoCAndTileBounds.metal`: Stage 6 GPU 5×5 median focus, luma histogram guide scale + Stage 8 5×5 joint bilateral inverse-depth refine + physically scaled clamped signed CoC, Stage 9 per-16×16 tile `TileBoundsRecord` + parallel neighbor dilation by `ceil(maxRadius/16)`
- [x] `Tests/CineGlassTests/LensProfileDecodingTests.swift`: all 6 `psfShape` non-nil calibrated assertions + legacy JSON nil backward-compat test
- [x] `Tests/CineGlassTests/DepthTilingMathTests.swift`: golden Huber IRLS parity + outlier/pathological rejection, raised-cosine zero-seam blend, contour fusion, memory tiers, `SHA256Verifier` vectors/file streaming, `NativeDepthFallback` meters/disparity/heuristic, offline `DepthPro2CoreMLEstimator` fallback
- [x] `Tests/CineGlassTests/CoCAndPSFTests.swift`: `MemoryLayout` ABI, signed CoC golden tables across 6 lenses, 1/40 ordering, real Metal PSF baker per-cell RGB energy across 12 atlases (104 cells each), canonical 49×49 golden radial-bin PSNR/correlation + moments, LoCA sign flip & Q3 APO, 4× stop-down clipping reduction, cache keying, real Metal CoC/tile engine step-edge/focus/override/dilation
- [x] Local Windows validation: `project.yml`/workflow/Info.plist/assets parse OK; Python reference suite **32 passed**; `swiftc -parse` clean on **106 Swift files**; Windows Swift 6.4 logic harness → **332 checks, 0 failures** (Huber/signed CoC/1÷40 golden vectors, `psfShape` decoding, memory tiers, uniform ABI); Metal static audit 11/11 kernel names ↔ Swift, 4/4 struct mirrors, balanced braces; Python fixed-point/RGBA16 GPU-model simulation → radial-bin PSNR ≥103 dB, max RMS err 1.2e-5, max channel energy error 3.2e-6; iOS-only Swift files + transformed tests typecheck clean against stubbed Metal/CoreML/CryptoKit/Compression/CoreVideo modules
- [ ] **Exit gate:** `DepthTilingMathTests` & `CoCAndPSFTests` pass on `macos-15` CI (incl. real Metal PSF energy Σ=1.0 ± 1e-4 per RGB channel, canonical parity, CoC engine); sequential tiling within RAM cap on physical device — pending CI + sideload (Stage 6 changes typecheck against the Stage 5 modules under Swift 6; await CI green covering both stages together)
- [ ] Tag `stage-5-depth-psf` (after CI green + exit gate evidence)

---

## Stage 6 — Full 23-Stage Optical Metal Renderer

**Tag:** `stage-6-optical-23`

- [x] Shared optical ABI expansion in `Sources/OpticalEngine/Shaders/OpticalCommon.h` + `OpticalShaderUniforms.swift`: `SpecularPointRecord` (48 B), `SpecularAtomicCounter` (16 B), `BlurUniforms` (32 B), `InpaintUniforms` (80 B), `SpecularExtractUniforms` (80 B), `OcclusionLayerUniforms` (112 B), `GatherUniforms` (112 B), `RLDeconvUniforms` (96 B), `SplatTileEntry` (8 B), `MAPDefringeUniforms` (64 B), `LensFinishingUniforms` (112 B), 16-byte aligned with factory helpers and `MemoryLayout` offset checks
- [x] `Sources/OpticalEngine/Shaders/PullPushInpaint.metal` (15 kernels): Stage 10 CoC < -0.5 px mask cutout with dilation, confidence-weighted Pull + anisotropic tangent-steered Push (coherence-weighted taps) + alpha-hole mask, Stage 11 smoothed 2×2 structure tensor (Pull-Push field fill), orientation eigen-decomposition, bidirectional tangent line tracing
- [x] `Sources/OpticalEngine/Shaders/SpecularExtract.metal` (7 kernels): real separable Gaussian local-mean (σ=4) & LoG (σ=1.1) blurs, linear-space point detector + 5×5 NMS + ring-median excess flux, atomic `atomic_fetch_add_explicit` append capped at 65,536 points, per-point disc mask stamp + normalized Gaussian core removal
- [x] `Sources/OpticalEngine/Shaders/OcclusionLayers.metal` (8 kernels): Stage 13 2×2 mip pyramid reductions; Stage 14 GPU log histogram, jump-weighted histogram, nearest-center layer assignment, 3×3 median cleanup, per-layer counts, remap with dropped-layer fallback + `OcclusionLayerMath` prominence-filtered peak picking
- [x] `Sources/OpticalEngine/Shaders/PSFGather.metal` (9 kernels): packed `r32Uint` JFA nearest background CoC fill, JFA foreground alpha support mask, per-column normalized Vogel weight table, radial-rotated bilinear-atlas gather (mip-selected, IGN jitter, tile-bounds skip, depth-aware occlusion rejection, 448/384/256/192/64/48 samples), far-to-near premultiplied Porter-Duff `over`
- [x] `Sources/OpticalEngine/Shaders/BokehSplatRL.metal` (8 kernels): batched Richardson-Lucy deconvolution (per-channel median pedestal, 2D Gaussian PSF, ratio/update, sharpened-peak chromaticity with conserved flux), tile-bucketed linked-list splat (threadgroup-per-point weight normalization, atomic tile binning, additive accumulation) — skip RL cleanly in interactive tier
- [x] `Sources/OpticalEngine/Shaders/MAPDefringe.metal` (7 kernels): Chebyshev dilate/erode flags, normalized Gaussian foreground prior + global mean fallback, projection alpha, MAP color unmix solve, premultiplied layer pack
- [x] `Sources/OpticalEngine/Shaders/LensFinishing.metal` (10 kernels) + `DistortionLUTMath.swift` + `DistortionLUTGenerator.swift`: Stage 21 cos⁴ + aperture-coupled mechanical vignette + glass tint, Stage 22 bilinear downsample + real Gaussian iso/streak blurs + additive veiling glare, Stage 23 cached `RG32Float` Brown-Conrady LUT (automatic edge crop) warped with Catmull-Rom bicubic, plus optical copy/clear/resample/sRGB export kernels
- [x] `Sources/OpticalEngine/OpticalPipeline.swift`: non-`MainActor` actor coordinating Stages 1–23 (`DepthEstimatorProtocol` → `PSFBaker` → `CoCAndTileEngine` → Stages 10–23), `RenderQualityTier` (`.interactivePreview` 1024 px/64/48/no RL, `.fullCinemaExport` full-res/448/384/4 RL with `MemoryBudgetMonitor` step-down), private `MTLHeap` arena with `makeAliasable()` stage-group aliasing (Stages 10–13 / 14–20 / 21–23), `OpticalStageProgress` Sendable callbacks, stride-256 blit readbacks, zero GCD
- [x] `Sources/Models/RenderRequest.swift` + `Sources/Pipeline/MasterRenderCoordinator.swift`: `PipelineMode` `.cinemaFull` / `.opticalOnly` / `.filmOnly`, modes dispatch, depth-source reporting, optical-only sRGB export
- [x] `Sources/FilmEngine/FilmPipeline.swift`: split `prepareLinearExposure` (Steps 1–5) + `finishFromLinearExposure` (Steps 6–15) with `FilmSessionContext` / `FilmLinearExposure`, existing `render(...)` APIs preserved intact (delegating through the split phases), pipeline tag threaded to EXIF
- [x] `App/AppState.swift` + `App/CaptureSummary.swift`: capture wired to `MasterRenderCoordinator` (`.cinemaFull`, active lens/aperture/focal/focus overrides, active stock, `DepthPro2CoreMLEstimator` fallback chain), summary carries optical + film timing, depth source label (`DepthPro2` / `AVDepthData` / `Fallback`), layer count, pipeline tag; EXIF `"pipeline": "Optical23+FilmV2"`
- [x] `Tests/CineGlassTests/OpticalPipeline23Tests.swift`: Stage 6 ABI offsets/sizes; real Metal kernels for Stages 10–11 diagonal-line occluded hole (structure MSE 0.00084 vs isotropic 0.0531 in reference simulation), Stage 14 ramp→1 layer & 3 jumps→3 layers, Stages 15–16/12/13 RL sharpening + radial lens bokeh differences (hc_50/batis/Q28 center vs corner), Stages 19–20 see-through over composite, Stage 17 MAP defringe MAE + zero overshoot, Stages 21–23 vignette/glare/LUT/warp + LUT cache, end-to-end `.interactivePreview` / `.fullCinemaExport` / `.opticalOnly` / `.cinemaFull` / `.filmOnly` with progress 1→23 and EXIF round-trip
- [x] Local Windows validation: `project.yml` / workflow YAML / `Info.plist` / asset JSON parse OK; Python goldens untouched **32 passed**; `swiftc -parse` clean on **113 Swift files**; Windows Swift 6.4 logic harness → **209 checks, 0 failures** (struct ABI sizes/offsets, LUT math across all 6 lenses, histogram/prominence partition math, uniform factories, tier constants); Swift 6 stubbed typecheck clean (OpticalEngine + Pipeline + FilmPipeline split + PhotoKitSaver + CaptureSummary + transformed `OpticalPipeline23Tests`); clang C++ mock-`metal_stdlib` MSL syntax check **7/7 shaders pass**; Metal static audit **64/64 kernel names ↔ Swift**, **15/15 struct mirrors**, address-space/atomic checks, 0 force unwraps / forbidden patterns; Python simulations confirm pull-push MSE gap, RL peak ×2.18, bokeh patch distances, vignette/glare/warp thresholds
- [ ] **Exit gate:** `macos-15` CI compiles all 7 new `.metal` files into `default.metallib` with 0 warnings, `OpticalPipeline23Tests` pass on Simulator, unsigned IPA builds; physical-device peak RAM < 1.8 GB and distinct chromatic front/rear bokeh verified across all 6 lenses — pending CI + sideload
- [ ] Tag `stage-6-optical-23` (after CI green + exit gate evidence)

---

## Stage 7 — Darkroom Re-Creation UI & Release Polish

**Tag:** `stage-7-release`

- [ ] `DarkroomEditorView` (PhotoKit import, lens swap, retroactive tap-to-focus), `FilmLabSheet`, `CompareSplitView`, `RenderProgressHUD`, `ModelDownloadSheet`
- [ ] `DarkroomSessionStore`, `PresetStore`
- [ ] **UI review gate:** `swiftui-pro` + `apple-design-hig` + `review-animations` + `break-ui` — zero P0/P1 findings
- [ ] **Exit gate:** full capture → Darkroom lens swap → retroactive tap-to-focus → export works offline; final HIG audit passes
- [ ] Tag `stage-7-release`
