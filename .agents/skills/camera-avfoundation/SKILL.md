---
name: camera-avfoundation
description: Mandatory AVFoundation camera rules for CineGlass (iOS 18+, Swift 6). Use when writing, reviewing, or changing anything in Sources/Camera, live preview, zoom switching, capture delegates, session warmup, camera permissions, or viewfinder control placement.
---

# Camera AVFoundation — CineGlass Mandatory Rules

These rules are non-negotiable for every stage that touches the camera. They encode the camera sections of `PLAN.md` (§3, §7, §8) and the Stage 1+ files in `Sources/Camera/`.

## 1. Live preview: `AVCaptureVideoPreviewLayer` only

- **MUST** use `AVCaptureVideoPreviewLayer` (bridged through `PreviewViewRepresentable`) for the live viewfinder. It is the only path that delivers low-latency, 60 fps HDR preview with correct color management and minimal battery/thermal cost.
- **NEVER** run the 23-stage Metal optical pipeline, the Film V2 pipeline, CoreML depth inference, or any per-frame heavy Metal post-processing on the live preview stream. Those run only on captured stills (Darkroom scrub tier / Full Cinema Export tier).
- Lightweight, non-destructive overlays (frame guides, focus reticle, HUD text) are SwiftUI layers **above** the preview layer, never pixel shaders on the preview.
- Keep the preview layer's `videoGravity` at `.resizeAspectFill` (or `.resizeAspect` inside the frame guide) and mirror the active lens aspect ratio with overlay geometry only.

## 2. `CameraActor`: one dedicated non-MainActor serial actor

- **ALL** `AVCaptureSession` work lives inside `CameraActor` — a Swift `actor` (never `@MainActor`, never a class with a `DispatchQueue`):
  - session creation, `beginConfiguration()` / `commitConfiguration()`, inputs/outputs (`AVCaptureDeviceInput`, `AVCapturePhotoOutput`, `AVCaptureVideoDataOutput`),
  - `AVCaptureDevice.DiscoverySession` queries and device selection,
  - zoom switching (`videoZoomFactor`, `ramp(toVideoZoomFactor:withRate:)`),
  - focus / exposure / white-balance locking (`setFocusModeLocked`, `setExposureModeCustom`, `setWhiteBalanceModeLocked`),
  - `AVCapturePhotoCaptureDelegate` and `AVCaptureVideoDataOutputSampleBufferDelegate` callbacks.
- **ZERO** `AVCaptureSession`, `AVCaptureDevice`, `AVCapturePhotoOutput`, or zoom/exposure calls on `MainActor`. UI reads immutable `Sendable` snapshots (e.g. `CameraTelemetry`, lens state) through `@Observable @MainActor` view models fed by `AsyncStream` / async getters.
- The **only** MainActor touch point is attaching the `AVCaptureVideoPreviewLayer` to a `UIView` in `PreviewViewRepresentable` and handing it the session from the actor. Never mutate session configuration from that view.
- `CameraActor` is the single writer/owner of camera state. Delegate callbacks are `nonisolated` and forward into the actor with `Task { await ... }` or an `AsyncStream` continuation — never `DispatchQueue.main.sync`, never GCD, never `@unchecked Sendable` without a documented reason.
- Launch `CameraActor.prepareAndStart()` with a `Task` at app startup; the app must not await it on the main thread.

## 3. Fast first frame (< 400 ms)

- Kick off `CameraActor.prepareAndStart()` **immediately** on app startup — before loading secondary sheets, PhotoKit assets, lens LUT/PSF bakes, depth models, or Film Lab data.
- Configure the session once on the actor, batch changes inside `beginConfiguration()` / `commitConfiguration()`, then call `session.startRunning()` off the main thread.
- Reuse the session for the app's lifetime; never tear down and rebuild it when switching lenses. Lens changes are hardware zoom ramps only.
- Defer all nonessential work (Darkroom caches, model downloads, telemetry cards) until after the first preview frame is on screen.
- Measure and keep the launch-to-first-frame path under 400 ms; any new work on that path needs a measured justification.

## 4. Permissions & `Info.plist`

`App/Info.plist` **must** always contain accurate, user-facing usage strings for:

| Key | Required value |
| :--- | :--- |
| `NSCameraUsageDescription` | `CineGlass needs camera access to capture cinematic RAW photos using physical lens and film simulations.` |
| `NSPhotoLibraryUsageDescription` | `CineGlass needs photo library access to import photos into the Darkroom for lens and film re-creation.` |
| `NSPhotoLibraryAddUsageDescription` | `CineGlass saves rendered cinematic photographs to your Photos library.` |

- Request camera access with `AVCaptureDevice.requestAccess(for: .video)`; handle `.denied` / `.restricted` with a clear, non-crashing state (no infinite spinner, no silent failure).
- Saving uses PhotoKit add-only authorization (`PHPhotoLibrary.requestAuthorization(for: .addOnly)`); Darkroom import requests read-write access. Never request broader access than the feature needs.
- Never remove, weaken, or repurpose these keys; if a feature's data use changes, update the copy in the same change.

## 5. One-handed bottom thumb reach (Apple HIG)

- Primary capture controls live in the **bottom thumb zone** (roughly the bottom third of the screen, inside the bottom safe area above the home indicator): `LensBarrelDial` → `ParameterControlStrip` → `ShutterActionBar`.
- Every interactive control is at least **44 × 44 pt** with comfortable spacing, respects Dynamic Type, and has an explicit VoiceOver label/hint. Respect `accessibilityReduceMotion` for haptics/animations and `accessibilityDifferentiateWithoutColor` for active-state indicators.
- Top HUD is read-only status (lens engraving, `AUTO`/`MAN` focal pill, `RAW` / film badges) inside the top safe area. Never put primary capture or mode controls at the top of the screen.
- Use `safeAreaInset` / safe-area-aware layout; never place controls under the home indicator or the Dynamic Island.

## 6. Review checklist (use before closing any camera stage)

- [ ] Live preview is `AVCaptureVideoPreviewLayer`; no Metal optical/film pipeline, depth model, or heavy per-frame post-processing touches the preview stream.
- [ ] Every `AVCaptureSession`, device, zoom, exposure, focus, and delegate call is isolated inside the non-`MainActor` `CameraActor`; zero AVFoundation session/device calls on `MainActor`.
- [ ] No GCD (`DispatchQueue`, `DispatchGroup`, semaphores); Swift 6 strict concurrency compiles cleanly.
- [ ] `CameraActor.prepareAndStart()` runs at launch before secondary work; launch-to-first-frame budget is < 400 ms.
- [ ] `App/Info.plist` contains all three usage strings above plus `ITSAppUsesNonExemptEncryption = false`.
- [ ] Primary controls are inside one-handed bottom thumb reach with ≥ 44 × 44 pt targets and VoiceOver labels.
