import CoreGraphics
import Foundation
@preconcurrency import Photos
import SwiftUI
import UIKit

/// Unified Gallery Photo Mode: the full photograph with the Rams editing controls integrated
/// directly at the bottom — replacing the old Lightbox → "Edit in Darkroom" modal hop.
///
/// Layout (top to bottom, zero glass chrome, zero loud outlines):
/// * **Single 44 pt top bar (`chassis`, 16 pt margins):** 44 × 44 `RamsIconButton` Back to Grid,
///   compact two-line monospaced optical readout, quiet Share + Delete icon buttons, and the
///   `Save` pill (`signalAmber` with `chassis` text when edits are modified/exportable, subtle
///   `tactileKey` when unmodified).
/// * **Untouchable photo stage (`opticalCanvas`):** edge-to-edge full-bleed photograph with zero
///   floating telemetry pills or borders; transient hairline reticle; clean depth map view.
/// * **Quiet utility strip (40 pt, zero box stroke):** Compare + Depth Map matte toggles, optional
///   Developer HUD telemetry or a subtle computing indicator, and the separated circular Reset key.
/// * **Integrated bottom settings deck (`chassis` / `recessedWell`):** typographic tabs
///   `Looks · Film · Lens · Depth · Tone` with a 2 pt `signalAmber` active underline.
struct GalleryPhotoEditorView: View {
    /// Linked CineGlass session metadata for the opened Photos asset.
    struct SessionLink: Equatable, Sendable {
        let sessionId: UUID
        let provenance: String
        let captureDate: Date?
    }

    private struct ToastMessage: Equatable {
        let message: String
        let isError: Bool
    }

    let asset: PHAsset
    let sessionLink: SessionLink?
    let darkroom: DarkroomState
    let onBackToGrid: () -> Void
    let onDeleted: () -> Void

    @State private var originalImage: UIImage?
    @State private var formatLabel: String?
    @State private var loadErrorMessage: String?
    @State private var actionErrorMessage: String?
    @State private var isClosing = false
    @State private var isWorking = false
    @State private var compareFraction: Double = 0.5
    @State private var shareItem: GalleryShareItem?
    @State private var showsShareOptions = false
    @State private var pendingShareTemporaryURL: URL?
    @State private var showsDeleteConfirmation = false
    @State private var actionTask: Task<Void, Never>?
    @State private var exportTask: Task<Void, Never>?
    @State private var toastDismissTask: Task<Void, Never>?
    @State private var developerHUDEnabled = DeveloperHUDSetting.isEnabled()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            let deckHeight = resolvedDeckHeight(availableHeight: proxy.size.height)
            ZStack(alignment: .top) {
                ThemeTokens.chassis.ignoresSafeArea()

                VStack(spacing: 0) {
                    topBar
                    GalleryPhotoStageView(
                        darkroom: darkroom,
                        originalImage: originalImage,
                        loadErrorMessage: loadErrorMessage,
                        compareFraction: $compareFraction,
                        onTapFocus: { point in
                            darkroom.tapToFocus(at: point)
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    utilityStrip
                    GalleryBottomDeck(darkroom: darkroom)
                        .frame(height: deckHeight)
                }

                toastOverlay
                    .padding(.horizontal, ThemeTokens.Layout.screenPadding)
                    .padding(.top, ThemeTokens.Layout.minTouchTarget + ThemeTokens.Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .top)
                    .allowsHitTesting(false)

                if showsShareOptions {
                    shareOptionsMenu
                        .transition(.opacity)
                }

                if showsDeleteConfirmation {
                    deleteConfirmation
                        .transition(.opacity)
                }
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .task(id: asset.localIdentifier) {
            await prepare()
        }
        .onDisappear {
            actionTask?.cancel()
            exportTask?.cancel()
            toastDismissTask?.cancel()
            cleanupSharedTemporaryFile()
        }
        .onChange(of: darkroom.renderSignature) { oldSignature, newSignature in
            // Stage 10E P0: tapping any film stock (including every monochrome stock, on any
            // sub-tab such as Lights) triggers an IMMEDIATE preview re-render (0 ms debounce);
            // other parameter scrubs keep the 110 ms debounce.
            let stockChanged = oldSignature.filmStockId != newSignature.filmStockId
            darkroom.schedulePreview(
                debounceMilliseconds: stockChanged ? 0 : DarkroomState.previewDebounceMilliseconds
            )
        }
        .onChange(of: darkroom.activeSessionId) { _, _ in
            compareFraction = 0.5
        }
        .onChange(of: activeToast) { _, toast in
            scheduleToastDismissal(for: toast)
        }
        .sheet(item: $shareItem, onDismiss: {
            cleanupSharedTemporaryFile()
        }) { item in
            GalleryActivityView(activityItems: item.activityItems)
        }
        .accessibilityElement(children: .contain)
    }

    private func resolvedDeckHeight(availableHeight: CGFloat) -> CGFloat {
        if dynamicTypeSize.isAccessibilitySize {
            return min(360, max(200, availableHeight * 0.46))
        }
        if availableHeight < 560 {
            // Landscape / compact height: keep the photo visible; the deck scrolls vertically.
            return min(220, max(150, availableHeight * 0.42))
        }
        return min(304, max(264, availableHeight * 0.34))
    }

    // MARK: - Single 44 pt top bar

    private var topBar: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            RamsIconButton(
                label: "Back to Grid",
                hint: "Returns to the photo contact sheet",
                action: closeToGrid
            ) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
            }

            readout
                .frame(maxWidth: .infinity)

            quietIconButton(
                systemImage: "square.and.arrow.up",
                label: darkroom.selectedFilmStock == nil ? "Share photo" : "Share photo or export LUT",
                tint: ThemeTokens.boneWhite,
                action: shareTapped
            )

            quietIconButton(
                systemImage: "trash",
                label: "Delete photo",
                tint: ThemeTokens.graphite,
                action: presentDeleteConfirmation
            )

            saveButton
        }
        .padding(.horizontal, ThemeTokens.Layout.screenPadding)
        .frame(height: ThemeTokens.Layout.minTouchTarget)
        .background(ThemeTokens.chassis)
    }

    private var readout: some View {
        VStack(spacing: 0) {
            Text(readoutLine1)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.62)
            Text(readoutLine2)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.68)
        }
        .multilineTextAlignment(.center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Photo details")
        .accessibilityValue("\(readoutLine1). \(readoutLine2)")
    }

    private var isSessionReady: Bool {
        darkroom.hasActiveSession
    }

    private var readoutLine1: String {
        if isSessionReady {
            let lensName = darkroom.selectedLens?.dialName ?? CameraNoneSelection.displayName
            return "\(lensName) · \(ParameterScale.formatAperture(darkroom.aperture))"
        }
        if asset.pixelWidth > 0, asset.pixelHeight > 0 {
            return "\(asset.pixelWidth)×\(asset.pixelHeight)"
        }
        return "Photo"
    }

    private var readoutLine2: String {
        if isSessionReady {
            if let stock = darkroom.selectedFilmStock {
                return Self.compactFilmName(stock)
            }
            return CameraNoneSelection.displayName
        }
        return formatLabel ?? "Photo"
    }

    private func quietIconButton(
        systemImage: String,
        label: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(isWorking)
        .opacity(isWorking ? 0.5 : 1)
        .accessibilityLabel(label)
    }

    private var saveButton: some View {
        let isExporting = darkroom.isExporting
        let canExport = darkroom.canExport
        let isEnabled = canExport && !isExporting
        let isHighlighted = darkroom.hasModifiedEdits && isEnabled
        let foreground: Color = isHighlighted
            ? ThemeTokens.chassis
            : (isEnabled || isExporting ? ThemeTokens.boneWhite : ThemeTokens.graphite)
        return Button(action: save) {
            HStack(spacing: 4) {
                if isExporting {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(ThemeTokens.boneWhite)
                }
                Text("Save")
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .lineLimit(1)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(minWidth: 56, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(isHighlighted ? ThemeTokens.signalAmber : ThemeTokens.tactileKey, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(isExporting ? "Saving to Photos" : "Save to Photos")
        .accessibilityValue(darkroom.hasModifiedEdits ? "Edited" : "Unmodified")
        .accessibilityHint("Renders at full resolution through the optical and film pipelines, then saves to Photos")
    }

    // MARK: - Quiet utility strip (40 pt visual bar, 44 pt touch targets)

    private var utilityStrip: some View {
        HStack(spacing: 0) {
            HStack(spacing: ThemeTokens.Spacing.xs) {
                utilityToggle(
                    systemImage: "rectangle.split.2x1",
                    label: "Compare before and after",
                    isActive: darkroom.isCompareEnabled,
                    isEnabled: darkroom.hasActiveSession,
                    isDimmed: !darkroom.isCompareEnabled && !darkroom.hasActiveSession
                ) {
                    darkroom.toggleCompareMode()
                }
                utilityToggle(
                    systemImage: "square.3.layers.3d",
                    label: "Depth map view",
                    isActive: darkroom.isDepthMapViewEnabled,
                    isEnabled: darkroom.hasActiveSession,
                    isDimmed: !darkroom.isDepthMapViewEnabled && !darkroom.hasDepthMap
                ) {
                    GalleryPhotoActions.toggleDepthMap(darkroom)
                }
            }
            .frame(width: 92, alignment: .leading)

            utilityCenter
                .frame(maxWidth: .infinity)

            ZStack {
                if darkroom.hasModifiedEdits {
                    resetButton
                        .transition(.opacity)
                }
            }
            .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
        }
        .padding(.horizontal, ThemeTokens.Layout.screenPadding)
        .frame(height: 40)
        .background(ThemeTokens.chassis)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: darkroom.hasModifiedEdits)
    }

    private func utilityToggle(
        systemImage: String,
        label: String,
        isActive: Bool,
        isEnabled: Bool,
        isDimmed: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isActive ? ThemeTokens.signalAmber : (isDimmed ? ThemeTokens.graphite : ThemeTokens.boneWhite))
                .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                .background(isActive ? ThemeTokens.tactileKey : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityLabel(label)
        .accessibilityValue(isActive ? "On" : "Off")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    @ViewBuilder
    private var utilityCenter: some View {
        if developerHUDEnabled {
            Text(darkroom.liveDepthStatusText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityLabel("Depth engine telemetry")
                .accessibilityValue(darkroom.liveDepthStatusText)
        } else if isComputing {
            HStack(spacing: 5) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.signalAmber)
                Text(computingLabel)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(computingLabel)
        } else {
            Color.clear
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    private var isComputing: Bool {
        darkroom.isExporting || darkroom.isEstimatingDepth || darkroom.isRendering
    }

    private var computingLabel: String {
        if darkroom.isExporting { return darkroom.exportProgress?.phaseBadge ?? "EXPORT" }
        if darkroom.isEstimatingDepth { return "DEPTH" }
        return "RENDERING"
    }

    private var resetButton: some View {
        Button {
            darkroom.resetEdits()
        } label: {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                .background(ThemeTokens.tactileKey, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Reset edits to original")
        .accessibilityHint("Restores lens, film, depth and tone controls to the photo's opening state")
    }

    // MARK: - Inline status toast (below the top bar, never blocking controls)

    private var activeToast: ToastMessage? {
        if let error = actionErrorMessage
            ?? loadErrorMessage
            ?? darkroom.errorMessage
            ?? darkroom.exportErrorMessage
            ?? darkroom.previewErrorMessage {
            return ToastMessage(message: error, isError: true)
        }
        if let success = darkroom.exportSuccessMessage {
            return ToastMessage(message: success, isError: false)
        }
        if let notice = darkroom.noticeMessage {
            return ToastMessage(message: notice, isError: false)
        }
        return nil
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast = activeToast {
            HStack(alignment: .top, spacing: 6) {
                Circle()
                    .fill(toast.isError ? ThemeTokens.instrumentRed : ThemeTokens.signalAmber)
                    .frame(width: 6, height: 6)
                    .padding(.top, 5)
                    .accessibilityHidden(true)
                Text(toast.message)
                    .font(.system(.footnote, weight: .medium))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .padding(.vertical, ThemeTokens.Spacing.sm)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ThemeTokens.recessedWell,
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
            )
            .transition(.opacity)
            .accessibilityElement(children: .combine)
        }
    }

    private func scheduleToastDismissal(for toast: ToastMessage?) {
        toastDismissTask?.cancel()
        guard let toast else { return }
        let isError = toast.isError
        toastDismissTask = Task {
            try? await Task.sleep(for: .seconds(isError ? 4.5 : 3.0))
            guard !Task.isCancelled else { return }
            if isError {
                if actionErrorMessage == toast.message { actionErrorMessage = nil }
                if loadErrorMessage == toast.message { loadErrorMessage = nil }
                if darkroom.errorMessage == toast.message
                    || darkroom.exportErrorMessage == toast.message
                    || darkroom.previewErrorMessage == toast.message {
                    darkroom.dismissError()
                }
            } else if darkroom.exportSuccessMessage == toast.message {
                darkroom.dismissExportSuccess()
            }
        }
    }

    // MARK: - Share menu (photo + 33³ .cube LUT export when a film stock is active)

    private var shareOptionsMenu: some View {
        ZStack {
            ThemeTokens.opticalCanvas.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture { dismissShareOptions() }
                .accessibilityHidden(true)

            GeometryReader { proxy in
                ScrollView {
                    ZStack(alignment: .center) {
                        Color.clear
                            .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                            .contentShape(Rectangle())
                            .onTapGesture { dismissShareOptions() }
                            .accessibilityHidden(true)

                        VStack(spacing: ThemeTokens.Spacing.sm) {
                            Text("Share")
                            .font(.system(.headline, weight: .semibold))
                            .foregroundStyle(ThemeTokens.boneWhite)
                            .multilineTextAlignment(.center)
                        Text(shareOptionsSubtitle)
                            .font(.footnote)
                            .foregroundStyle(ThemeTokens.graphite)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        shareOptionButton(
                            title: "Share Photo",
                            accessibilityLabel: "Share photo",
                            accessibilityHint: "Opens the system share sheet for the rendered photo",
                            fill: ThemeTokens.tactileKey,
                            labelColor: ThemeTokens.boneWhite
                        ) {
                            dismissShareOptions()
                            sharePhoto()
                        }
                        shareOptionButton(
                            title: "Export .cube LUT (Rec.709)",
                            accessibilityLabel: "Export .cube LUT Rec.709",
                            accessibilityHint: "Bakes this film stock as a 33 point cube LUT for Rec.709 or sRGB",
                            fill: ThemeTokens.tactileKey,
                            labelColor: ThemeTokens.boneWhite
                        ) {
                            dismissShareOptions()
                            exportCubeLUT(target: .rec709)
                        }
                        shareOptionButton(
                            title: "Export .cube LUT (Display P3)",
                            accessibilityLabel: "Export .cube LUT Display P3",
                            accessibilityHint: "Bakes this film stock as a 33 point cube LUT for Display P3",
                            fill: ThemeTokens.tactileKey,
                            labelColor: ThemeTokens.boneWhite
                        ) {
                            dismissShareOptions()
                            exportCubeLUT(target: .displayP3)
                        }
                        shareOptionButton(
                            title: "Cancel",
                            accessibilityLabel: "Cancel",
                            accessibilityHint: "Closes the share menu without sharing",
                            fill: ThemeTokens.chassis,
                            labelColor: ThemeTokens.graphite
                        ) {
                            dismissShareOptions()
                        }
                    }
                        .padding(ThemeTokens.Spacing.xl)
                        .frame(maxWidth: 420)
                        .background(
                            ThemeTokens.recessedWell,
                            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                        )
                        .padding(.horizontal, ThemeTokens.Spacing.xl)
                        .padding(.vertical, ThemeTokens.Spacing.lg)
                    }
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private var shareOptionsSubtitle: String {
        guard let stock = darkroom.selectedFilmStock else { return "CineGlass" }
        let name = Self.compactFilmName(stock)
        return "\(name) · 33³ .cube LUT with active Film Lab timing"
    }

    private func shareOptionButton(
        title: String,
        accessibilityLabel: String,
        accessibilityHint: String,
        fill: Color,
        labelColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(labelColor)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, ThemeTokens.Spacing.md)
                .padding(.vertical, ThemeTokens.Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(fill, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(accessibilityHint)
    }

    // MARK: - Destructive delete confirmation

    private var deleteConfirmation: some View {
        ZStack {
            ThemeTokens.opticalCanvas.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture { dismissDeleteConfirmation() }
                .accessibilityHidden(true)

            VStack(spacing: ThemeTokens.Spacing.md) {
                Text("Delete Photo?")
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .multilineTextAlignment(.center)
                Text("This removes the photo from your Photos library.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.graphite)
                    .multilineTextAlignment(.center)
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    confirmationButton(
                        title: "Cancel",
                        accessibilityLabel: "Cancel",
                        fill: ThemeTokens.tactileKey,
                        labelColor: ThemeTokens.boneWhite,
                        fontWeight: .semibold,
                        action: dismissDeleteConfirmation
                    )
                    confirmationButton(
                        title: "Delete",
                        accessibilityLabel: "Confirm delete photo",
                        fill: ThemeTokens.instrumentRed,
                        labelColor: ThemeTokens.boneWhite,
                        fontWeight: .bold,
                        action: {
                            dismissDeleteConfirmation()
                            performDelete()
                        }
                    )
                }
            }
            .padding(ThemeTokens.Spacing.xl)
            .background(
                ThemeTokens.recessedWell,
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
            )
            .padding(ThemeTokens.Spacing.xl)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func confirmationButton(
        title: String,
        accessibilityLabel: String,
        fill: Color,
        labelColor: Color,
        fontWeight: Font.Weight,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.body, weight: fontWeight))
                .foregroundStyle(labelColor)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(fill, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Provenance formatting

    /// Compact CineGlass provenance line: `Q 28 · f/1.7 · Vision3 500T · 12 MP`.
    static func cineGlassProvenance(
        record: DarkroomSessionRecord,
        lensName: String?,
        filmName: String?
    ) -> String {
        var tokens: [String] = []
        if !CameraNoneSelection.isNone(record.lensId), let lensName, !lensName.isEmpty {
            tokens.append(lensName)
        }
        if record.aperture.isFinite, record.aperture > 0 {
            tokens.append(ParameterScale.formatAperture(record.aperture))
        }
        if !CameraNoneSelection.isNone(record.filmStockId), let filmName, !filmName.isEmpty {
            tokens.append(filmName)
        }
        if let megapixels = megapixelText(width: record.pixelWidth, height: record.pixelHeight) {
            tokens.append(megapixels)
        }
        if tokens.isEmpty, record.pixelWidth > 0, record.pixelHeight > 0 {
            tokens.append("\(record.pixelWidth)×\(record.pixelHeight)")
        }
        return tokens.joined(separator: " · ")
    }

    /// Compact film stock display name (`Vision3 500T · Kodak 2383` → `Vision3 500T`).
    static func compactFilmName(_ film: FilmStockProfile) -> String {
        let compact = film.displayName.components(separatedBy: " · ").first ?? film.displayName
        let trimmed = compact.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? CameraNoneSelection.displayName : trimmed
    }

    private static func megapixelText(width: Int, height: Int) -> String? {
        guard width > 0, height > 0 else { return nil }
        let megapixels = Int((Double(width) * Double(height) / 1_000_000.0).rounded(.down))
        guard megapixels >= 1 else { return nil }
        return "\(megapixels) MP"
    }

    // MARK: - Loading & actions

    private func prepare() async {
        loadErrorMessage = nil
        actionErrorMessage = nil
        compareFraction = 0.5
        developerHUDEnabled = DeveloperHUDSetting.isEnabled()
        formatLabel = GalleryPhotoLibrary.shared.formatLabel(for: asset)
        let identifier = asset.localIdentifier

        let full = await GalleryPhotoLibrary.shared.requestFullImage(for: asset)
        guard !Task.isCancelled, !isClosing, asset.localIdentifier == identifier else { return }
        originalImage = full

        if let sessionLink {
            await darkroom.start(
                initialSessionId: sessionLink.sessionId,
                photosAssetIdentifier: asset.localIdentifier
            )
            guard !Task.isCancelled, !isClosing else { return }
            // Vault session missing (e.g. cleared storage): import the Photos asset as a fresh
            // non-destructive session so the editor controls still work.
            if darkroom.activeSessionId == nil,
               let data = await GalleryPhotoLibrary.shared.requestImageData(for: asset) {
                guard !Task.isCancelled, !isClosing else { return }
                await darkroom.importPhoto(data: data, assetIdentifier: asset.localIdentifier)
            }
        } else {
            let data = await GalleryPhotoLibrary.shared.requestImageData(for: asset)
            guard !Task.isCancelled, !isClosing, asset.localIdentifier == identifier else { return }
            await darkroom.start()
            guard !Task.isCancelled, !isClosing else { return }
            if let data {
                await darkroom.importPhoto(data: data, assetIdentifier: asset.localIdentifier)
            } else {
                loadErrorMessage = "Couldn't load this photo."
            }
        }
    }

    private func closeToGrid() {
        isClosing = true
        actionTask?.cancel()
        actionTask = nil
        exportTask?.cancel()
        exportTask = nil
        toastDismissTask?.cancel()
        toastDismissTask = nil
        onBackToGrid()
    }

    private func shareTapped() {
        guard !isWorking else { return }
        if darkroom.selectedFilmStock == nil {
            sharePhoto()
        } else {
            actionErrorMessage = nil
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                showsDeleteConfirmation = false
                showsShareOptions = true
            }
        }
    }

    private func dismissShareOptions() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            showsShareOptions = false
        }
    }

    private func sharePhoto() {
        guard !isWorking else { return }
        actionErrorMessage = nil
        if let originalImage {
            shareItem = GalleryShareItem(payload: .image(resolvedShareImage(original: originalImage)))
            return
        }
        isWorking = true
        actionTask?.cancel()
        actionTask = Task {
            let resolved = await GalleryPhotoLibrary.shared.requestFullImage(for: asset)
            guard !Task.isCancelled else { return }
            isWorking = false
            if let resolved {
                originalImage = resolved
                shareItem = GalleryShareItem(payload: .image(resolvedShareImage(original: resolved)))
            } else {
                actionErrorMessage = "Couldn't load this photo to share."
            }
        }
    }

    private func exportCubeLUT(target: CubeLUTExporter.Target) {
        guard !isWorking, let stock = darkroom.selectedFilmStock else { return }
        actionErrorMessage = nil
        isWorking = true
        actionTask?.cancel()
        let overrides = darkroom.effectiveLabSettings.toOverrides()
        actionTask = Task {
            do {
                let cube = try await CubeLUTExporter.makeLUT(
                    stock: stock,
                    overrides: overrides,
                    target: target
                )
                guard !Task.isCancelled else {
                    isWorking = false
                    return
                }
                let url = try CubeLUTExporter.writeTemporaryFile(cube, stock: stock, target: target)
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: url)
                    isWorking = false
                    return
                }
                pendingShareTemporaryURL = url
                isWorking = false
                shareItem = GalleryShareItem(payload: .file(url))
            } catch {
                guard !Task.isCancelled else {
                    isWorking = false
                    return
                }
                isWorking = false
                actionErrorMessage = "Couldn't export LUT: \(error.localizedDescription)"
            }
        }
    }

    private func cleanupSharedTemporaryFile() {
        guard let url = pendingShareTemporaryURL else { return }
        try? FileManager.default.removeItem(at: url)
        pendingShareTemporaryURL = nil
    }

    /// Rendered edited image when edits exist, otherwise the original photo immediately.
    private func resolvedShareImage(original: UIImage) -> UIImage {
        guard darkroom.hasModifiedEdits else { return original }
        return darkroom.renderedImage ?? darkroom.displayedRenderedImage ?? original
    }

    private func save() {
        guard darkroom.canExport, exportTask == nil else { return }
        actionErrorMessage = nil
        exportTask = Task {
            await darkroom.exportToPhotos()
            exportTask = nil
        }
    }

    private func presentDeleteConfirmation() {
        guard !isWorking else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            showsShareOptions = false
            showsDeleteConfirmation = true
        }
    }

    private func dismissDeleteConfirmation() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            showsDeleteConfirmation = false
        }
    }

    private func performDelete() {
        guard !isWorking else { return }
        isWorking = true
        actionErrorMessage = nil
        actionTask?.cancel()
        actionTask = Task {
            let success = await GalleryPhotoLibrary.shared.delete(asset)
            guard !Task.isCancelled else { return }
            isWorking = false
            if success {
                isClosing = true
                onDeleted()
            } else {
                actionErrorMessage = "Couldn't delete this photo. Check Photos permission."
            }
        }
    }
}

// MARK: - Share sheet

private enum GallerySharePayload {
    case image(UIImage)
    case file(URL)
}

private struct GalleryShareItem: Identifiable {
    let id = UUID()
    let payload: GallerySharePayload

    var activityItems: [Any] {
        switch payload {
        case .image(let image): [image]
        case .file(let url): [url]
        }
    }
}

private struct GalleryActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
