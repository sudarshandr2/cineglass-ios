# BLOAT_AUDIT.md — Read-Only Bloat & Duplication Audit

**Scope:** `cineglass-ios` at the current working tree (207 app/source Swift files, 20 test Swift files, 22 Metal/headers (20 `.metal` + 2 `.h`), 49 resource JSONs).
**Status:** Cleanup Slice 1 executed **Batch A + Batch B** (12 orphan files deleted; `RAWCaptureManager` merged into `CapturePipeline` / `DarkroomSessionStore`; `FocusPlaneMath` inlined test-local into `CoCAndPSFTests`; `CaptureSummary` pruned to `timestamp` + `summaryText`; the 67 safe-to-delete §3 declarations removed with the 15 Stage 9C keepers protected). Batches C and D remain report-only — no shader, model, or test-only Photochemical edits were made.
**Method:** (1) strip comments/strings/previews, build a type-reference graph across `App/`, `Sources/`, `Tests/CineGlassTests/`; (2) BFS reachability from `@main CineGlassApp`; manually verify extension-only members (`amberActiveRing`, `viewfinderPlacement` are live); (3) raw identifier counts across all Swift files for member-level dead checks; (4) normalized function-body hashing for exact-duplicate helpers; (5) cross-check resource JSON rosters against loaders.
**Baseline checks:** `swiftc -parse` → exit 0 on 227 Swift files; `python -m pytest Tests/PythonReference -q` → **32 passed**.

---

## 1. Orphaned / unreachable Swift files — deleted in Cleanup Slice 1

All 12 files below were deleted in Cleanup Slice 1. `App/CineGlassBootstrapInfo.swift` was kept as the `CineGlassSmokeTests` fixture, and `App/CaptureSummary.swift` was pruned to its two live fields (`timestamp` + `summaryText`).

None of these is reachable from `@main CineGlassApp` → `CameraRootView` or from any test. **12 files, 1,058 lines.**

| # | File | Lines | Evidence | Proposed action |
| ---: | :--- | ---: | :--- | :--- |
| 1 | `App/StageOneCameraHarnessView.swift` | 84 | No references outside its own file; `CineGlassApp` roots `CameraRootView` (survived Stage 1, superseded Stage 2) | Delete |
| 2 | `App/StageOneControlStrip.swift` | 128 | Only referenced by `StageOneCameraHarnessView` | Delete with #1 |
| 3 | `App/StageOneTelemetryBar.swift` | 114 | Only referenced by `StageOneCameraHarnessView` (private `TelemetryStat`, `SupportBadge` inside) | Delete with #1 |
| 4 | `App/StageZeroLaunchView.swift` | 41 | No references outside its own file; `CineGlassApp` no longer presents it | Delete |
| 5 | `App/StageZeroHeader.swift` | 36 | Only referenced by `StageZeroLaunchView` | Delete with #4 |
| 6 | `App/DeviceTelemetryCard.swift` | 82 | Only referenced by `StageZeroLaunchView` | Delete with #4 |
| 7 | `Sources/UI/Viewfinder/CaptureInspectorSheet.swift` | 368 | Zero references outside its own file; ROADMAP §Stage 7 already records `DarkroomEditorView` replaced it as the thumbnail entry | Delete |
| 8 | `Sources/UI/Viewfinder/CaptureTelemetryLine.swift` | 9 | Only referenced by `CaptureInspectorSheet` | Delete with #7 |
| 9 | `Sources/UI/Viewfinder/InspectorFileTile.swift` | 36 | Only referenced by `CaptureInspectorSheet` | Delete with #7 |
| 10 | `Sources/Camera/LiveHistogramTap.swift` | 133 | Whole file is a legacy `AVCaptureVideoDataOutput` histogram tap; only comments in `LiveFrameBroker`, `CameraSessionQueue`, `DepthPro2WorkerQueue` mention its name. `LiveFrameBroker` owns the single live video output | Delete |
| 11 | `Sources/Depth/DepthEstimationInput+Capture.swift` | 20 | Extension `init(width:height:rgbLinear:metadata:depthArchive:)` has zero call sites; both production and all test `DepthEstimationInput(...)` calls use `exifFocalLength35mm:` | Delete |
| 12 | `Sources/Models/ParameterScaleStep.swift` | 7 | `ParameterScaleStep` has zero references in `App/`, `Sources/`, or `Tests/`; `ParameterScale` uses parallel `labels`/`values` arrays directly | Delete |

**Subtotal:** `84 + 128 + 114 + 41 + 36 + 82 + 368 + 9 + 36 + 133 + 20 + 7 = 1,058` lines across 12 files.

### 1.1 Cascades to decide in the same approval

- **`App/CineGlassBootstrapInfo.swift` (52 lines)** — after deleting #4–#6, its only remaining consumers are `Tests/CineGlassTests/CineGlassSmokeTests.swift` (3 tests). Either keep it explicitly as a test fixture or retarget/replace the smoke tests and delete it (13 files / 1,110 lines total).
- **`App/CaptureSummary.swift` (299 lines)** — after deleting #7, live UI still reads `lastCapture?.timestamp` and `lastCapture?.summaryText` (`PortraitBottomDeck.swift:41`, `LandscapeBottomBar.swift:15`). The remaining ~30 fields (`rawByteCount`, `hasFilmV2Render`, `photoSaveStatus`, `opticalLayerCount`, `depthSourceLabel`, `pipelineTag`, …) and 8 initializer call sites in `AppState.swift` become dead. Collapse the model to the two live fields (or compute `summaryText` directly in `AppState`) instead of keeping inspector telemetry alive for nobody.
- **Dead `AppState` / `DarkroomState` APIs** in section 3 were also built for the retired Stage 1/2 UI; deleting them in the same hygiene slice avoids a second pass.

---

## 2. Test-only / unwired features — do NOT delete without product decision

Reachable only from tests, never from `CineGlassApp`. Not "orphaned" in the compiler sense, but zero users in the shipping app.

| Feature | Files | Lines | Only consumers | Notes |
| :--- | :--- | ---: | :--- | :--- |
| 23-stock photochemical engine | `Sources/FilmEngine/PhotochemicalEngine.swift` (409) · `Sources/FilmEngine/Shaders/PhotochemicalStages.metal` (315) · `Sources/Models/ScannerProfile.swift` (92) · `Sources/Models/NegativeInspectionMode.swift` (26) | 842 | `Tests/CineGlassTests/FilmStockSearchAndCatalogTests.swift` (28 `Photochemical` matches; `PhotochemicalEngine` 3) | ROADMAP Stage 9B lists this as a delivered feature; nothing in `App/` or `Sources/UI/` instantiates it. Decide: wire it into a product surface, or delete engine + shader + models + its tests together. |
| Focus-plane median helpers | `Sources/OpticalEngine/FocusPlaneMath.swift` | 117 | One call: `Tests/CineGlassTests/CoCAndPSFTests.swift:860` (`FocusPlaneMath.medianFocusDistance`) | Not called by `OpticalPipeline`/`CoCAndTileEngine`; either wire into Stage 6 or inline into the test and delete. |

**Test dependencies to update if deleted:** `FilmStockSearchAndCatalogTests.swift` (451 lines; also tests live `FilmStockLoader`/`FilmStockSearchEngine`, so only its photochemical tests would go) and one call in `CoCAndPSFTests.swift` (1,059 lines).

---

## 3. Dead types & unused members inside otherwise-live files

**Cleanup Slice 1 executed:** 67 safe-to-delete declarations were removed (including the `RAWCaptureManager` dead members and the `CaptureSummary` cascade). The 15 Stage 9C keepers were protected: `AppState.setAspectRatio(_:)`, `AppState.activePhysicalLensSummary`, `DarkroomState.activeFilmEditSidecar`, `DarkroomState.updateFilmEditSidecar(_:)`, `PhotochemicalInspection.meanOriginalRGB()`, `ThemeTokens` (`activeHairline`, `matteScrim`, `Layout.xl`, `Layout.screenPadding`, `Layout.reticleSize`), `ViewfinderLayoutMetrics` (`minimumFilmStockWidth`, `compactHistogramWidth`, `mediumHistogramWidth`, `fullHistogramWidth`), and `ModelInstallerModel.compactBadge`. All 4 Photochemical files remain untouched except `ScannerProfile.shadowLift` / `printGamma`, which were deleted.

Criterion: declaration plus **zero** textual references in any other Swift file (comments/strings excluded), verified by raw count across `App/`, `Sources/`, and `Tests/CineGlassTests/`. Swift does not warn on unused internal/private methods or constants, so these compile silently. **81 items** (2 dead types + 79 dead members). Line numbers are declaration lines.

### App/

| File | Dead member(s) |
| :--- | :--- |
| `App/AppState.swift` | `setAspectRatio(_:)` :403 · `activePhysicalLensSummary` :569 · `isRAWActive` :729 · `activePopover` :1034 · `isAnyPanelPresented` :1039 · `openPanel(_:)` :1050 · `togglePopover(_:)` :1059 · `dismissPopover()` :1063 · `cycleFilmStock()` :1361 · `cycleFrameGuide()` :1439 · `resolvedFrameGuideCaption` :1454 |
| `App/CaptureSummary.swift` | `depthKilobytes` :282 (the `rawKilobytes` / `heifKilobytes` / `rawText` / text builders at :280–:293 are only used by the dead `CaptureInspectorSheet`, so they die with section 1.1) |
| `App/DarkroomState.swift` | `activeFilmEditSidecar` :112 · `updateFilmEditSidecar(_:)` :219 (exposes a second sidecar access path; `FilmEditSidecar` is read/written through other state) |
| `App/RenderProgressState.swift` | `encodingPhase` :42 |

### Sources/Camera/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/Camera/CameraActor.swift` | `liveFrameStream()` :239 · `depthFocalLength35mm()` :426 · `currentControlState()` :651 · `isSessionRunning()` :660 |
| `Sources/Camera/CameraError.swift` | `isActionableRealDeviceFailure` :30 |
| `Sources/Camera/CapturePipeline.swift` | `processedCodecName` :47 · `isDepthSupportedByHardware` :74 |
| `Sources/Camera/FocalLengthMapper.swift` | `minHardwareFocalLength35mm` :42 · `maxHardwareFocalLength35mm` :52 |
| `Sources/Camera/HardwareLensCatalog.swift` | `ultraWideStandardStops` :200 · `wideStandardStops` :201 |
| `Sources/Camera/LiveHistogramMath.swift` | `peakFraction(_:)` :107 |
| `Sources/Camera/RAWCaptureManager.swift` | **type** `CapturedRawNegative` :7 (only returned by dead `storeCapturedDNG`) · `bestBayerRAWFormat(for:)` :64 · `is14BitBayer(_:)` :69 · `storeCapturedDNG(_:id:in:)` :85 · `dngUniformTypeIdentifier` :101 (live: `preferredBayerPixelFormat(from:)`, `importExternalDNG(_:into:)`) |

### Sources/Depth/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/Depth/DepthPro2CoreMLEstimator.swift` | `defaultCompiledModelURL()` :137 |
| `Sources/Depth/DepthPro2ModelTier.swift` | `approximateByteSize` :28 · `minimumRecommendedRAMGB` :74 · `huggingFaceDirectoryName` :91 · `steppedDown` :159 · `highRAMThresholdBytes` :271 · `midRAMThresholdBytes` :273 · `largeModelCapBytes` :275 |
| `Sources/Depth/ModelDownloader.swift` | `refreshInstalledState(for:)` :570 |

### Sources/FilmEngine/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/FilmEngine/FilmPipeline.swift` | `runNegativeFadeStage(...)` :1311 (private, never called) |
| `Sources/FilmEngine/FilmPipelineEngine.swift` | `makeLUTTexture(cubeText:)` :264 (private, never called) |
| `Sources/FilmEngine/ProcessZeroMath.swift` | `maximumExposureGainEV` :51 · `exposureGainEV(_:)` :181 · `developDisplay(...)` :243 (the CPU `developDisplay` path is unused; GPU path is live) |
| `Sources/FilmEngine/RawDemosaic.swift` | `demosaicRAW(...)` :108 |
| `Sources/FilmEngine/PhotochemicalEngine.swift` (test-only file) | `PhotochemicalInspection.meanOriginalRGB()` :158 (and `PhotochemicalInspection` has no external consumers) |

### Sources/Models/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/Models/FilmLabSettings.swift` | `resetPrinterLightsToNeutral()` :97 |
| `Sources/Models/FilmStockMetadata.swift` | `OrangeMask.c41CineStill` :57 · `OrangeMask.resolvedDMaxRGB(_:)` :59 |
| `Sources/Models/LensProfile.swift` | `formatDisplayName` :265 |
| `Sources/Models/ScannerProfile.swift` (test-only file) | `shadowLift` :60 · `printGamma` :72 |
| `Sources/Models/ViewfinderPanel.swift` | `isScrubber` :46 |

### Sources/OpticalEngine/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/OpticalEngine/CoCAndTileEngine.swift` | `cocPxValues()` :112 |
| `Sources/OpticalEngine/OcclusionLayerMath.swift` | `selectCenters(...)` :207 · `layerBounds(centers:)` :236 |
| `Sources/OpticalEngine/OpticalPipeline.swift` | `uint32Buffer(_:)` :348 · `readFloat2(_:)` :1527 · `writePointRecords(_:to:)` :1538 · `readSharedR32(_:)` :3488 · `readTextureR32Float(_:)` :3604 · `readTextureUInt32(_:)` :3623 |
| `Sources/OpticalEngine/OpticalShaderUniforms.swift` | **type** `OpticalMathConstants` :807–:822 (all 15 constants unreferenced; generic names such as `atlasCols` are separate members elsewhere) |
| `Sources/OpticalEngine/PSFBaker.swift` | `fieldHeights` :60 · `readAtlasRGB(from:)` :463 |

### Sources/Storage/ + Sources/UI/

| File | Dead member(s) |
| :--- | :--- |
| `Sources/Storage/DarkroomSessionStore.swift` | `deleteAllSessions()` :445 |
| `Sources/UI/DesignSystem/ThemeTokens.swift` | `activeHairline` :58 · `matteScrim` :103 · `Layout.xl` :114 · `Layout.screenPadding` :135 · `Layout.reticleSize` :144 |
| `Sources/UI/DesignSystem/ViewfinderLayoutMetrics.swift` | `minimumTouchTarget` :73 · `minimumFilmStockWidth` :74 · `compactHistogramWidth` :75 · `mediumHistogramWidth` :76 · `fullHistogramWidth` :77 · `toastTopY` :548 |
| `Sources/UI/Onboarding/ModelInstallerModel.swift` | `showsFallbackNotice` :87 · `compactBadge` :153 · `saveFields()` :308 |

> **Not dead (verified)** despite looking like it: `amberActiveRing` (used by `FocalStopButton`, `HardwareFocalStopsStrip`), `viewfinderPlacement` (4 viewfinder views), `PSFSign.atlasKey` (tests), `ModelInstallerModel.percentText` (string interpolation), `DarkroomTopBar.compactPipelineMode` (same-file use).

---

## 4. Duplicate helpers

### 4.1 Exact body copies (normalized function-body hash matches)

| Helper | Locations | Body | Notes |
| :--- | :--- | ---: | :--- |
| `bindUniform` (generic `setBytes`) | `FilmPipeline.swift:1759` · `CoCAndTileEngine.swift:753` · `OpticalPipeline.swift:1588` · `PSFBaker.swift:477` | 6L | Identical body in 4 actors |
| `dispatchThreads` | `LivePreviewRenderer.swift:216` · `FilmPipelineEngine.swift:302` · `PatentRayTracePSFBaker.swift:492` | 8L | Identical body in 3 Metal owners |
| `sanitizedDisplayValue` | `FilmPipeline.swift:1685` · `PhotoKitSaver.swift:371` | 6L | Identical finite-clamp helper; `PhotoKitSaver` already owns display quantization (`quantize8`/`quantize16`) |
| `readUInt32Buffer` / `readUInt32Array` | `FilmPipeline.swift:1692` · `CoCAndTileEngine.swift:742` · `OpticalPipeline.swift:1522` | 4L | Identical buffer→`[UInt32]` copy |
| `run` (queue bridge) | `CameraSessionQueue.swift:28` · `DepthPro2WorkerQueue.swift:22` | 11L | Same `withCheckedThrowingContinuation` + `queue.async` bridge; differs only in property/error type |
| `rgb` / `rgbFromRGBA` | `FilmPipelineEngine.swift:350` · `OpticalPipeline.swift:1575` | 11L | Identical RGBA→RGB packing |
| `sectionTitle(_:)` | `FilmLabSheet.swift:237` · `LensEditorPanel.swift:156` | 6L | Identical `Text` styling |
| `encodeKawase` | `LivePreviewRenderer.swift:202` · `FilmPipelineEngine.swift:288` | 9L | Identical encoder setup; also duplicated kernel-name constants `kawaseDownKernel`/`kawaseUpKernel` (`LivePreviewRenderer.swift:36–37` vs `FilmPipelineEngine.swift:74–75`) |
| `appendUInt16` / `appendUInt32` / `appendUInt64` | `MetricDepthCacheCodec.swift:124` · `:131` · `:138` | 6L each | Three copies of the same little-endian append inside one file; one generic helper suffices |
| `commitAndWait` (near-exact) | `FilmPipeline.swift:1534` · `FilmPipelineEngine.swift:311` · `PhotochemicalEngine.swift:398` · `ProcessZeroPipeline.swift:358` · `CoCAndTileEngine.swift:586` · `OpticalPipeline.swift:1238` · `PatentRayTracePSFBaker.swift:501` · `PSFBaker.swift:418` | 12L | Eight copies differing only in thrown error type/message |
| `makeCommandBuffer` / `makeEmptyBuffer` / `makeBuffer` / `makePSO` / `pipelineState` / `encode2D` / `encode1D` | `FilmPipeline.swift:1505,1527,1548,1555,1580` · `OpticalPipeline.swift:1215,1231,1252,1279` · `CoCAndTileEngine.swift:488,495,568,575,579` · `PSFBaker.swift:401,411` · `FilmPipelineEngine.swift:91` · `PhotochemicalEngine.swift:202` · `PatentRayTracePSFBaker.swift:139,471,483` | 4–15L | Same Metal boilerplate re-declared per actor (21 declarations across the 7 files listed) |

**Recommendation (later slice, Swift only, zero shader edits):** consolidate into one shared Metal helper (e.g. one file with `makeCommandBuffer`, `commitAndWait`, `dispatchThreads`, `bindUniform`, `encode2D/1D`, `readUInt32Buffer`, queue-bridge `run`, `sanitizedDisplayValue`). Each has ≥2 concrete callers, so it clears the "no single-caller abstraction" rule in `AGENTS.md`.

### 4.2 Semantic duplicates / drift risks (not textually identical)

| Concern | Locations | Drift / risk |
| :--- | :--- | :--- |
| EV100 formula | `ManualExposureController.ev100(iso:shutterSeconds:aperture:)` `ManualExposureController.swift:21` vs `DarkroomState.ev100(aperture:shutterSeconds:iso:)` `App/DarkroomState.swift:1207` (used at :655, :1097) | Same physics; invalid-input behavior differs (Darkroom clamps, `ManualExposureController` returns `0`). `AppState` uses the controller; Darkroom uses its own copy. Keep `ManualExposureController.ev100` canonical. |
| Aperture clamping | `ManualExposureController.clampedAperture(_:for:)` `ManualExposureController.swift:59` vs `PresetStore.clampedAperture(_:)` `PresetStore.swift:147` | Preset validation clamps recipes to hard-coded `0.95...16.0` while the camera clamps to the mounted lens's `[physicalMinAperture, maxAperture]`; a recipe can be persisted at a stop its lens cannot reach. |
| Depth-source display strings | `CaptureSummary.depthSourceLabel(for:)` `CaptureSummary.swift:166` vs `DarkroomState.depthSourceLabel(for:)` `DarkroomState.swift:1188` (+ `depthSourceBadge` :1199) | Two independent `switch DepthSource` mappings with different wording; collapses naturally when the dead CaptureSummary telemetry is removed (section 1.1). |
| Profile loader boilerplate | `FilmStockLoader.decodeProfiles/profileURL/sorted` `FilmStockProfile.swift:325–399` vs `LensProfileLoader.decodeProfiles/profileURL/sorted` `LensProfile.swift:330–372` | Same bundle lookup + JSON decode + sort scaffolding duplicated for two model types (2 concrete callers → a small generic loader is justified). |
| Little-endian `readUInt32` | `ModelZipExtractor.swift:222` (`Data`) vs `MetricDepthCacheCodec.swift:145` (`[UInt8]`) | Same 4-byte little-endian assembly written twice. Low priority. |
| Viewfinder/Lab private SwiftUI helpers | `lensChip(_:)` `LensApertureSheet.swift:50` vs `LensEditorPanel.swift:33` · `inlineResetButton` `LensApertureSheet.swift:158` vs `OpticsDrawer.swift:136` · `pipelineButton(_:)` `OpticsDrawer.swift:107` vs `LensEditorPanel.swift:127` · `effectSlider` `FilmLabSheet.swift:183` vs `FilmLabPopover.swift:183` · `loadThumbnail()` `DarkroomSessionRow.swift:121` vs `CaptureThumbnailButton.swift:52` | Near-duplicate private helpers; `effectSlider` and `loadThumbnail` have small styling/input differences, so unify only after the dead-file deletion slice. |
| Duplicate constants | `fullFrameDiagonalMM = 43.2666` `HardwareFocalMatcher.swift:45` vs `OpticalPrescription.swift:42` · `shutterTouchSize = 80` `ThemeTokens.swift:142` vs `ViewfinderLayoutMetrics.swift:63` | Same numeric truth in two owners; pick one canonical constant to prevent silent divergence. |

---

## 5. Clean findings (no action)

- **Resources:** all 26 `Resources/LensProfiles` JSONs match `LensProfileLoader.profileFileNames` (6) + `patentProfileFileNames` (20); all 23 `Resources/FilmStocks` JSONs match `FilmStockLoader.profileFileNames` (4) + `additionalProfileFileNames` (19). No orphan profile JSONs.
- **Canonical ownership is not forked** at file level: one session owner (`CameraActor`), one Depth Pro 2 actor, one 23-stage optical actor, one Film V2 actor, one Chromagraph actor, one session store, one PhotoKit saver. The duplication found is helper-level (section 4), not parallel pipelines.
- **`project.yml` automatically compiles every file under `App/`, `Sources/`, `Resources/`**, so the dead Swift files in section 1 are currently built into the app target; deleting files requires no `project.yml` edit. Metal shader deletion (`PhotochemicalStages.metal`, section 2) needs only the product decision, also no `project.yml` edit.

---

## 6. Suggested approval batches (no edits made)

| Batch | Contents | Est. net line reduction | Risk | Status |
| :--- | :--- | ---: | :--- | :--- |
| **A — Dead orphan files** | Section 1 items #1–#12; then prune `CaptureSummary` to live fields; decide `CineGlassBootstrapInfo` + smoke tests | −1,058 (up to −1,110 with bootstrap + CaptureSummary dead fields beyond −1,058) | Low; no engine/shader/model changes. Requires simulator/CI build check after deletion. | ✅ Done — Cleanup Slice 1 |
| **B — Dead members** | Section 3 (81 items) | ~−350 lines (estimate) | Low; Swift-only, compiler verifies. | ✅ Done — Cleanup Slice 1 (67 removed, 15 Stage 9C keepers protected, 5 RAWCaptureManager helpers merged/deleted) |
| **C — Duplicate consolidation** | Section 4.1 shared Metal helper + queue bridge + `sanitizedDisplayValue` + UI helpers | ~−150 lines | Medium; touches actors/UI but zero shader edits. Own slice (≤800 net, ≤10 files per `AGENTS.md`); split per subsystem if needed. | ⬜ Not started |
| **D — Test-only features** | Section 2 photochemical engine + `FocusPlaneMath` | −959 lines | Product decision; changes Stage 9B claims/tests. | 🟡 Partial — `FocusPlaneMath` inlined test-local into `CoCAndPSFTests` and deleted (Cleanup Slice 1); Photochemical engine/shader/models/tests untouched |

**Not verifiable on Windows:** actual iOS Simulator/device compile after any deletion (this audit is static + `swiftc -parse` + pytest only). Exact 3–5 physical-iPhone checks are only needed after an approved deletion slice lands; this report changes no runtime code.
