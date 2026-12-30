import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Photographer-friendly Settings sheet opened from the viewfinder gear.
///
/// Layout (top to bottom):
/// * **Viewfinder** — live depth radio list (`Off` / `AI Depth` / `AI Fast` / `LiDAR`) with the
///   strict activation gate intact, plus `Lens Blur` | `Depth Map` preview mode when active.
/// * **Darkroom & Export** — Portrait Hair Refinement, Depth Engine 2×2 selector and Detail Level
///   menu picker.
/// * **Storage** — downloaded size summary and confirmed removal of all models.
/// * **Advanced** — collapsed `DisclosureGroup` with the performance pill, compact live model
///   (`AI Fast`) installer, manual Files + mirror install, active model/FOV reinstall rows,
///   engine runtime tools and Debug Logs.
struct ModelDownloadSheet: View {
    @Bindable var installer: ModelInstallerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsFileImporter = false
    @State private var compactImportPending = false
    @State private var showsRemoveConfirmation = false
    @State private var showsCustomMirror = false
    @State private var showsDebugLogs = false
    @State private var importErrorMessage: String?
    @State private var incompleteBreadcrumb: String?
    @State private var isAdvancedExpanded = false
    @State private var liveDepth = LiveDepthCoordinator.shared
    /// Darkroom depth refinement toggle (persisted, default ON).
    @State private var visionPersonMattingEnabled = VisionPersonDepthFusion.isVisionPersonMattingEnabled()
    /// Capture / Darkroom film renderer (`Standard V2` default, `Spectral V3 (Beta)` opt-in).
    @State private var filmEngineVersion = FilmEngineVersion.current

    /// Quiet grouped surfaces used across the Settings sheet.
    enum Palette {
        /// #141416 — primary grouped card surface.
        static let surface = Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 22.0 / 255.0)
        /// #1C1C1F — elevated rows, fields and pills.
        static let elevated = Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 31.0 / 255.0)
        /// Subtle 0.5–1 pt hairline border.
        static let hairline = Color.white.opacity(0.08)
        static let cornerRadius: CGFloat = 16
    }

    private enum ScrollAnchor: Hashable {
        case advanced
    }

    private var settingsAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.22)
    }

    /// `.zip` archives plus CoreML package / folder types accepted by the Files importer.
    private static let importContentTypes: [UTType] = {
        var types: [UTType] = [.zip, .package, .folder]
        if let mlpackage = UTType(filenameExtension: "mlpackage") {
            types.append(mlpackage)
        }
        if let mlmodelc = UTType(filenameExtension: "mlmodelc") {
            types.append(mlmodelc)
        }
        return types
    }()

    var body: some View {
        ZStack {
            ThemeTokens.obsidian.ignoresSafeArea()

            ScrollViewReader { scrollProxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        header
                        if let crumb = incompleteBreadcrumb {
                            DarkroomBannerView(
                                kind: .error,
                                message: "Previous session stopped during \(crumb)."
                            ) {
                                ActionBreadcrumb.clear()
                                incompleteBreadcrumb = nil
                            }
                            .accessibilityLabel("Previous session stopped during \(crumb)")
                        }
                        messageBanners
                        viewfinderSection(scrollProxy: scrollProxy)
                        darkroomExportSection
                        storageSection
                        advancedSection
                        licenseFootnote
                    }
                    .padding(.horizontal, ThemeTokens.Spacing.lg)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .task {
            if incompleteBreadcrumb == nil {
                incompleteBreadcrumb = ActionBreadcrumb.incomplete()
            }
            await installer.start()
            if !trimmedURL.isEmpty {
                showsCustomMirror = true
            }
        }
        .onChange(of: filmEngineVersion) { _, newVersion in
            FilmEngineVersion.save(newVersion)
        }
        .onChange(of: installer.downloadURLString) { _, _ in
            importErrorMessage = nil
        }
        .onChange(of: installer.sha256Hex) { _, _ in
            importErrorMessage = nil
        }
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: Self.importContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert(liveDepthBlockedAlertTitle, isPresented: liveDepthBlockedAlertBinding) {
            switch installer.liveDepthBlockedReason {
            case .modelMissingS:
                Button("Download") {
                    Task { await installer.downloadPendingLiveDepthModel() }
                }
                Button("Cancel", role: .cancel) {
                    installer.cancelLiveDepthBlockedPrompt()
                }
            case .modelMissingCompact:
                Button("Download") {
                    Task { await installer.downloadPendingLiveDepthModel() }
                }
                Button("Import Model") {
                    Task { @MainActor in
                        // Let the alert finish dismissing before presenting Files.
                        try? await Task.sleep(for: .milliseconds(250))
                        compactImportPending = true
                        showsFileImporter = true
                    }
                }
                Button("Cancel", role: .cancel) {
                    installer.cancelLiveDepthBlockedPrompt()
                }
            case .hardwareDeviceUnavailable:
                Button("OK", role: .cancel) {
                    installer.cancelLiveDepthBlockedPrompt()
                }
            default:
                Button("OK", role: .cancel) {
                    installer.cancelLiveDepthBlockedPrompt()
                }
            }
        } message: {
            Text(liveDepthBlockedAlertMessage)
        }
        .sheet(isPresented: $showsDebugLogs) {
            DebugLogsSheet()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("Settings")
                .font(.title.weight(.bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .background(Palette.elevated, in: Circle())
                    .overlay {
                        Circle().strokeBorder(Palette.hairline, lineWidth: 0.75)
                    }
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close settings")
        }
        .padding(.top, 4)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 4)
    }

    private var rowSeparator: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(height: 0.5)
            .accessibilityHidden(true)
    }

    private var messageBanners: some View {
        Group {
            if let error = importErrorMessage ?? installer.lastError {
                DarkroomBannerView(kind: .error, message: error) {
                    importErrorMessage = nil
                    installer.clearMessages()
                }
            } else if let info = installer.infoMessage {
                DarkroomBannerView(kind: .success, message: info)
            }
        }
    }

    // MARK: - 1. Viewfinder

    private func viewfinderSection(scrollProxy: ScrollViewProxy) -> some View {
        let hardwareAvailable = CameraActor.hardwareDepthDeviceAvailable()
        let hardwareReady = hardwareAvailable && liveDepth.hardwareFormatCompatible
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Viewfinder")
            VStack(spacing: 0) {
                ForEach(LiveDepthApproach.allCases) { approach in
                    liveDepthRow(
                        approach,
                        hardwareAvailable: hardwareAvailable,
                        hardwareReady: hardwareReady,
                        scrollProxy: scrollProxy
                    )
                    if approach != .hardwareDepth {
                        rowSeparator.padding(.leading, 16)
                    }
                }
            }
            .settingsCard()

            if liveDepth.mode != .off {
                previewModePicker
                    .transition(.opacity)
            }
            if liveDepth.mode == .hardwareDepth, !liveDepth.hardwareFormatCompatible {
                Text("LiDAR depth needs 12 MP HEIF.")
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .padding(.horizontal, 4)
            }
        }
        .animation(settingsAnimation, value: liveDepth.mode != .off)
    }

    private func liveDepthRow(
        _ approach: LiveDepthApproach,
        hardwareAvailable: Bool,
        hardwareReady: Bool,
        scrollProxy: ScrollViewProxy
    ) -> some View {
        let isSelected = liveDepth.mode == approach
        let badge = liveDepthBadgeText(
            for: approach,
            hardwareAvailable: hardwareAvailable,
            hardwareReady: hardwareReady
        )
        return Button {
            requestLiveDepth(approach, scrollProxy: scrollProxy)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(liveDepthTitle(for: approach))
                        .font(.body.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(liveDepthSubtitle(for: approach))
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if let badge {
                    Text(badge)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Palette.elevated, in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Palette.hairline, lineWidth: 0.75)
                        }
                }
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isBusy)
        .opacity(installer.isBusy ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(liveDepthTitle(for: approach))
        .accessibilityValue(liveDepthAccessibilityValue(isSelected: isSelected, badge: badge))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(liveDepthSubtitle(for: approach))
    }

    private func requestLiveDepth(_ approach: LiveDepthApproach, scrollProxy: ScrollViewProxy) {
        if approach == .compactDepthPro2S, !installer.isCompactLiveModelInstalled {
            withAnimation(settingsAnimation) {
                isAdvancedExpanded = true
                scrollProxy.scrollTo(ScrollAnchor.advanced, anchor: .top)
            }
        }
        Task { await installer.requestLiveDepthMode(approach) }
    }

    private func liveDepthTitle(for approach: LiveDepthApproach) -> String {
        switch approach {
        case .off: "Off"
        case .depthPro2S: "AI Depth"
        case .compactDepthPro2S: "AI Fast"
        case .hardwareDepth: "LiDAR"
        }
    }

    private func liveDepthSubtitle(for approach: LiveDepthApproach) -> String {
        switch approach {
        case .off: "Standard sharp viewfinder"
        case .depthPro2S: "Smooth neural blur on any lens"
        case .compactDepthPro2S: "Faster low-latency neural preview"
        case .hardwareDepth: "Instant hardware depth · 12 MP HEIF"
        }
    }

    private func liveDepthBadgeText(
        for approach: LiveDepthApproach,
        hardwareAvailable: Bool,
        hardwareReady: Bool
    ) -> String? {
        switch approach {
        case .off:
            return nil
        case .depthPro2S:
            return installer.installedTiers.contains(.s) ? "Ready" : "51 MB"
        case .compactDepthPro2S:
            return installer.isCompactLiveModelInstalled ? "Ready" : "Not Installed"
        case .hardwareDepth:
            if hardwareReady { return "Ready" }
            return hardwareAvailable ? "12 MP HEIF" : "Unavailable"
        }
    }

    private func liveDepthAccessibilityValue(isSelected: Bool, badge: String?) -> String {
        let status: String
        if let badge {
            status = isSelected ? "Selected, \(badge)" : badge
        } else {
            status = isSelected ? "Selected" : "Not selected"
        }
        return status
    }

    private var previewModePicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Preview Mode")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.secondaryInk)
                .padding(.horizontal, 4)
            HStack(spacing: 4) {
                ForEach(LiveDepthVisualization.allCases) { mode in
                    previewModeButton(mode)
                }
            }
            .padding(4)
            .settingsCard()
        }
    }

    private func previewModeButton(_ mode: LiveDepthVisualization) -> some View {
        let isSelected = liveDepth.visualization == mode
        return Button {
            liveDepth.setVisualization(mode)
        } label: {
            Text(previewModeTitle(mode))
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.82))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    isSelected ? ThemeTokens.tungstenAmber.opacity(0.14) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(previewModeTitle(mode))
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func previewModeTitle(_ mode: LiveDepthVisualization) -> String {
        switch mode {
        case .bokeh: "Lens Blur"
        case .heatmap: "Depth Map"
        }
    }

    private var liveDepthBlockedAlertBinding: Binding<Bool> {
        Binding(
            get: {
                guard let reason = installer.liveDepthBlockedReason else { return false }
                return !reason.isHUDNoticeOnly
            },
            set: { presented in
                if !presented {
                    installer.dismissLiveDepthBlockedPromptPresentation()
                }
            }
        )
    }

    private var liveDepthBlockedAlertTitle: String {
        switch installer.liveDepthBlockedReason {
        case .modelMissingS: "AI Depth Needs a Model"
        case .modelMissingCompact: "AI Fast Needs a Model"
        case .hardwareDeviceUnavailable: "LiDAR Unavailable"
        default: "Live Depth"
        }
    }

    private var liveDepthBlockedAlertMessage: String {
        switch installer.liveDepthBlockedReason {
        case .modelMissingS:
            "Download the 51 MB AI Depth model to use it in the viewfinder."
        case .modelMissingCompact:
            "Download or import the Compact Live Model to use AI Fast."
        case .hardwareDeviceUnavailable:
            "Hardware depth isn't available on this iPhone."
        case .hardwareFormatIncompatible:
            "Switch to 12 MP HEIF to use LiDAR depth."
        case nil:
            ""
        }
    }

    // MARK: - 2. Darkroom & Export

    private var darkroomExportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Darkroom & Export")
            VStack(alignment: .leading, spacing: 0) {
                hairRefinementRow
                rowSeparator.padding(.leading, 16)
                depthEngineBlock
                rowSeparator.padding(.leading, 16)
                detailLevelBlock
            }
            .settingsCard()
        }
    }

    private var hairRefinementRow: some View {
        Toggle(isOn: $visionPersonMattingEnabled) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Portrait Hair Refinement")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text("Keeps dark hair and portrait edges crisp.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(ThemeTokens.tungstenAmber)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .onChange(of: visionPersonMattingEnabled) { _, enabled in
            VisionPersonDepthFusion.setVisionPersonMattingEnabled(enabled)
        }
        .accessibilityLabel("Portrait Hair Refinement")
        .accessibilityValue(visionPersonMattingEnabled ? "On" : "Off")
        .accessibilityHint("Keeps dark hair and portrait edges crisp.")
    }

    private var depthEngineBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Depth Engine")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.secondaryInk)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(DepthPro2ModelTier.allCases) { tier in
                    depthTierTile(tier)
                }
            }
            if installer.selectedTier == .l || installer.selectedTier == .h {
                Text("Works best on high-memory iPhones.")
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func depthTierTile(_ tier: DepthPro2ModelTier) -> some View {
        let isSelected = installer.selectedTier == tier
        let isInstalled = installer.installedTiers.contains(tier)
        let isDownloading = installer.downloadingTier == tier
        return Button {
            Task { await installOrSelectTier(tier) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Text(tierTitle(tier))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if isDownloading {
                        progressRing(fraction: installer.progressFraction ?? 0)
                    } else if isInstalled {
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isSelected ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.72))
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "arrow.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(ThemeTokens.tungstenAmber)
                            .accessibilityHidden(true)
                    }
                }
                Text(tierSizeLabel(tier))
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .background(
                isSelected ? ThemeTokens.tungstenAmber.opacity(0.10) : Palette.elevated,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber.opacity(0.55) : Palette.hairline,
                        lineWidth: 0.75
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isBusy || installer.downloadingTier != nil)
        .opacity((installer.isBusy || installer.downloadingTier != nil) && !isDownloading ? 0.55 : 1)
        .accessibilityLabel("\(tierTitle(tier)) depth engine, \(tierSizeLabel(tier))")
        .accessibilityValue(tierAccessibilityValue(isSelected: isSelected, isInstalled: isInstalled, isDownloading: isDownloading))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(isInstalled ? "Selects this depth engine." : "Downloads and installs this depth engine.")
    }

    private func installOrSelectTier(_ tier: DepthPro2ModelTier) async {
        guard !installer.isBusy else { return }
        if installer.selectedTier != tier {
            await installer.selectTier(tier)
        }
        if !installer.installedTiers.contains(tier) {
            await installer.downloadFromHuggingFace()
        }
    }

    private func tierTitle(_ tier: DepthPro2ModelTier) -> String {
        switch tier {
        case .s: "Light"
        case .b: "Pro"
        case .l: "Ultra"
        case .h: "Max"
        }
    }

    private func tierSizeLabel(_ tier: DepthPro2ModelTier) -> String {
        switch tier {
        case .s: "51 MB"
        case .b: "188 MB · Recommended"
        case .l: "891 MB"
        case .h: "1.6 GB"
        }
    }

    private func tierAccessibilityValue(isSelected: Bool, isInstalled: Bool, isDownloading: Bool) -> String {
        var parts: [String] = [isSelected ? "Selected" : "Not selected"]
        if isDownloading {
            parts.append("downloading")
        } else {
            parts.append(isInstalled ? "installed" : "not installed")
        }
        return parts.joined(separator: ", ")
    }

    private func progressRing(fraction: Double) -> some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        return ZStack {
            Circle()
                .stroke(Color.white.opacity(0.12), lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(clamped, 0.06))
                .stroke(ThemeTokens.tungstenAmber, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }

    private var detailLevelBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                Text("Detail Level")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Spacer(minLength: 8)
                detailLevelMenu
            }
            if let capped = detailLevelCappedFootnote {
                Text(capped)
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var detailLevelMenu: some View {
        Menu {
            ForEach(DepthPro2ResolutionPreference.allCases) { preference in
                Button {
                    Task { await installer.selectResolutionPreference(preference) }
                } label: {
                    if preference == installer.selectedResolutionPreference {
                        Label(detailLevelName(preference), systemImage: "checkmark")
                    } else {
                        Text(detailLevelName(preference))
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Text(detailLevelName(installer.selectedResolutionPreference))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ThemeTokens.secondaryInk)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 0.75)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .disabled(installer.isBusy)
        .accessibilityLabel("Detail Level")
        .accessibilityValue(detailLevelName(installer.selectedResolutionPreference))
    }

    private func detailLevelName(_ preference: DepthPro2ResolutionPreference) -> String {
        switch preference {
        case .auto: "Auto"
        case .res640x360: "Fast"
        case .res854x480: "Balanced"
        case .res896x512: "Sharp"
        case .res1138x640: "High"
        case .res1280x720: "Max"
        }
    }

    private var detailLevelCappedFootnote: String? {
        let preference = installer.selectedResolutionPreference
        guard preference != .auto, let desired = preference.function else { return nil }
        guard installer.activeResolutionLabel != desired.label else { return nil }
        let actualFunction = DepthPro2ResolutionFunction.allCases.first { $0.label == installer.activeResolutionLabel }
        let actualName = actualFunction.map { detailLevelName(DepthPro2ResolutionPreference(function: $0)) } ?? "Auto"
        return "Adjusted to \(actualName) on this iPhone to protect memory."
    }

    // MARK: - 3. Storage

    private var storageSection: some View {
        let canRemove = canRemoveModels
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle("Storage")
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Downloaded Models")
                        .font(.body)
                        .foregroundStyle(ThemeTokens.opticalWhite)
                    Text(installedStorageSummary)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
                Button {
                    showsRemoveConfirmation = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash")
                            .font(.footnote.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("Remove Downloaded Models")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(canRemove ? ThemeTokens.danger : ThemeTokens.danger.opacity(0.45))
                    .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .background(
                        ThemeTokens.danger.opacity(canRemove ? 0.09 : 0.04),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(ThemeTokens.danger.opacity(canRemove ? 0.32 : 0.14), lineWidth: 0.75)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(CineGlassPressStyle())
                .disabled(!canRemove)
                .accessibilityLabel("Remove downloaded models")
                .accessibilityHint("Removes every downloaded depth model from this iPhone after confirmation.")
            }
            .padding(16)
            .settingsCard()
        }
        .alert("Remove Downloaded Models?", isPresented: $showsRemoveConfirmation) {
            Button("Remove Models", role: .destructive) {
                Task { await installer.removeModel() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes every downloaded depth model from this iPhone. You can download them again anytime.")
        }
    }

    private var hasAnyInstalledModel: Bool {
        !installer.installedTiers.isEmpty || installer.isFOVModelInstalled || installer.isCompactLiveModelInstalled
    }

    private var canRemoveModels: Bool {
        hasAnyInstalledModel && !installer.isBusy
    }

    private var installedStorageSummary: String {
        var totalMB = installer.installedTiers.reduce(0) { $0 + $1.packageSizeMB }
        if installer.isFOVModelInstalled {
            totalMB += DepthPro2FOVModel.shared.packageSizeMB
        }
        let hasCompact = installer.isCompactLiveModelInstalled
        guard totalMB > 0 || hasCompact else { return "No models downloaded" }
        if totalMB == 0, hasCompact {
            return "AI Fast model downloaded on device"
        }
        let sizeText: String = totalMB >= 1000
            ? String(format: "%.1f GB", Double(totalMB) / 1000.0)
            : "\(totalMB) MB"
        if hasCompact {
            return "\(sizeText) + AI Fast downloaded on device"
        }
        return "\(sizeText) downloaded on device"
    }

    // MARK: - 4. Advanced

    private var advancedSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            DisclosureGroup(isExpanded: $isAdvancedExpanded) {
                VStack(alignment: .leading, spacing: 14) {
                    filmEngineCard
                    performancePillCard
                    compactLiveModelCard
                    manualModelInstallCard
                    activeModelAndFOVCard
                    DepthRuntimeCard(installer: installer)
                    debugLogsCard
                }
                .padding(.top, 12)
            } label: {
                HStack {
                    Text("Advanced")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.72))
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityAddTraits(.isHeader)
            }
            .tint(ThemeTokens.secondaryInk)
            .padding(.horizontal, 4)
        }
        .id(ScrollAnchor.advanced)
    }

    private var filmEngineCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Film Engine")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text("Standard V2 is the default film renderer")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Menu {
                ForEach(FilmEngineVersion.allCases, id: \.self) { version in
                    Button {
                        filmEngineVersion = version
                    } label: {
                        if version == filmEngineVersion {
                            Label(version.displayName, systemImage: "checkmark")
                        } else {
                            Text(version.displayName)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(filmEngineVersion.displayName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 0.75)
                }
            }
            .accessibilityLabel("Film Engine")
            .accessibilityValue(filmEngineVersion.displayName)
            .accessibilityHint("Chooses the film renderer for captures and Darkroom exports.")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .settingsCard()
    }

    private var performancePillCard: some View {
        Toggle(isOn: Binding(
            get: { liveDepth.showsTelemetryPill },
            set: { liveDepth.setShowsTelemetryPill($0) }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Live Performance Pill")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text("FPS · ms overlay on the viewfinder")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
            }
        }
        .tint(ThemeTokens.tungstenAmber)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 56)
        .settingsCard()
        .accessibilityLabel("Live Performance Pill")
        .accessibilityValue(liveDepth.showsTelemetryPill ? "On" : "Off")
    }

    private var compactLiveModelCard: some View {
        let installed = installer.isCompactLiveModelInstalled
        let downloadDisabled = installer.isBusy || !installer.isCompactModelURLValid
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Compact Live Model")
                        .font(.body.weight(.medium))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                    Text("Used by AI Fast")
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
                Spacer(minLength: 8)
                if installed {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityHidden(true)
                    Text("Installed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
                } else {
                    Text("Not Installed")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
            }
            fieldLabel("HTTPS .zip URL")
            settingsTextField(
                placeholder: "https://example.com/model.zip",
                text: $installer.compactModelURLString,
                keyboard: .URL,
                accessibilityLabel: "Compact live model URL"
            )
            .onChange(of: installer.compactModelURLString) { _, _ in
                installer.saveCompactModelURL()
                importErrorMessage = nil
            }
            if !installer.compactModelURLString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               let validation = installer.compactModelURLValidationMessage {
                Text(validation)
                    .font(.caption)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let fraction = installer.compactDownloadProgress {
                progressBar(fraction: fraction)
            }
            Button {
                Task { await installer.downloadCompactLiveModelFromURL() }
            } label: {
                HStack(spacing: 6) {
                    if installer.isInstallingCompact {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ThemeTokens.tungstenAmber)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ThemeTokens.tungstenAmber)
                            .accessibilityHidden(true)
                    }
                    Text("Download")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                }
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 0.75)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(downloadDisabled)
            .opacity(downloadDisabled ? 0.5 : 1)
            .accessibilityLabel("Download compact live model")
            .accessibilityHint("Downloads the HTTPS .zip archive and installs it for AI Fast.")
            Button {
                compactImportPending = true
                showsFileImporter = true
            } label: {
                secondaryButtonLabel(icon: "folder.badge.plus", title: "Import from Files")
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(installer.isBusy)
            .opacity(installer.isBusy ? 0.5 : 1)
            .accessibilityLabel("Import compact live model from Files")
            .accessibilityHint("Installs a local model file for AI Fast.")
        }
        .padding(16)
        .settingsCard()
    }

    private var manualModelInstallCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Manual Model Install")
                .font(.body.weight(.medium))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 8)
            Button {
                compactImportPending = false
                showsFileImporter = true
            } label: {
                optionRowLabel(icon: "folder.badge.plus", title: "Import from Files")
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(installer.isBusy)
            .opacity(installer.isBusy ? 0.55 : 1)
            .accessibilityLabel("Import model from Files")
            .accessibilityHint("Installs a local model file for the active depth engine.")
            rowSeparator.padding(.leading, 16)
            Button {
                withAnimation(settingsAnimation) {
                    showsCustomMirror.toggle()
                }
            } label: {
                optionRowLabel(
                    icon: "link",
                    title: "Custom Mirror URL",
                    chevron: showsCustomMirror ? "chevron.up" : "chevron.down"
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Custom Mirror URL")
            .accessibilityValue(showsCustomMirror ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows the archive URL and optional integrity check fields.")
            if showsCustomMirror {
                customMirrorFields
                    .padding(.horizontal, 16)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
        }
        .settingsCard()
    }

    private func optionRowLabel(
        icon: String,
        title: String,
        chevron: String? = nil
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(width: 28, height: 28)
                .background(Palette.elevated, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ThemeTokens.opticalWhite)
            Spacer(minLength: 8)
            if let chevron {
                Image(systemName: chevron)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var customMirrorFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Archive URL")
            settingsTextField(
                placeholder: "https://example.com/model.zip",
                text: $installer.downloadURLString,
                keyboard: .URL,
                accessibilityLabel: "Model archive URL"
            )
            fieldLabel("SHA-256 (optional)")
            settingsTextField(
                placeholder: "64 hex characters",
                text: $installer.sha256Hex,
                keyboard: .asciiCapable,
                accessibilityLabel: "Expected SHA-256 digest, optional"
            )
            Button {
                Task { await installer.download() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(canUseMirror ? ThemeTokens.tungstenAmber : ThemeTokens.tungstenAmber.opacity(0.4))
                        .accessibilityHidden(true)
                    Text("Download from Mirror")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canUseMirror ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.45))
                }
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.hairline, lineWidth: 0.75)
                }
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!canUseMirror)
            .accessibilityLabel("Download and install from custom mirror")
        }
    }

    private var activeModelAndFOVCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            activeModelRow
            rowSeparator.padding(.leading, 16)
            fovHeadRow
        }
        .settingsCard()
    }

    private var activeModelRow: some View {
        let tier = installer.selectedTier
        let installed = installer.installedTiers.contains(tier)
        let busy = installer.isBusy
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Active Model")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text("\(tierTitle(tier)) · \(tierSizeLabel(tier))")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 8)
            Button {
                Task { await installer.downloadFromHuggingFace() }
            } label: {
                actionPillLabel(
                    icon: installed ? "arrow.clockwise" : "arrow.down",
                    title: installed ? "Reinstall" : "Install",
                    isBusy: busy
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(busy)
            .opacity(busy ? 0.55 : 1)
            .accessibilityLabel(installed ? "Reinstall active depth model" : "Install active depth model")
            .accessibilityValue(installed ? "Installed" : "Not installed")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 60)
    }

    private var fovHeadRow: some View {
        let installed = installer.isFOVModelInstalled
        let busy = installer.isBusy
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Perspective Calibration")
                    .font(.body)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text(installed ? "FOV Head · Installed" : "FOV Head · 91 MB")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.secondaryInk)
            }
            Spacer(minLength: 8)
            Button {
                Task { await installer.downloadFOVFromHuggingFace() }
            } label: {
                actionPillLabel(
                    icon: installed ? "arrow.clockwise" : "arrow.down",
                    title: installed ? "Reinstall" : "Install",
                    isBusy: busy
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(busy)
            .opacity(busy ? 0.55 : 1)
            .accessibilityLabel(installed ? "Reinstall perspective calibration" : "Install perspective calibration")
            .accessibilityValue(installed ? "Installed" : "Not installed")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 60)
    }

    private func actionPillLabel(icon: String, title: String, isBusy: Bool) -> some View {
        HStack(spacing: 5) {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.tungstenAmber)
            } else {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
        }
        .padding(.horizontal, 12)
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .background(Palette.elevated, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Palette.hairline, lineWidth: 0.75)
        }
        .contentShape(Capsule())
    }

    private var debugLogsCard: some View {
        Button {
            showsDebugLogs = true
        } label: {
            optionRowLabel(
                icon: "doc.text.magnifyingglass",
                title: "Debug Logs",
                chevron: "chevron.right"
            )
        }
        .buttonStyle(CineGlassPressStyle())
        .settingsCard()
        .accessibilityLabel("Debug Logs")
        .accessibilityValue("Opens current, previous and system logs with copy, share and clear")
    }

    private var licenseFootnote: some View {
        Text("Depth models are published by Apple under the Apple Machine Learning Research Model License for non-commercial research use. CineGlass never bundles model weights.")
            .font(.caption)
            .foregroundStyle(ThemeTokens.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    // MARK: - Shared field / button helpers

    private var trimmedURL: String {
        installer.downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canUseMirror: Bool {
        !installer.isBusy && !trimmedURL.isEmpty
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(ThemeTokens.secondaryInk)
    }

    private func settingsTextField(
        placeholder: String,
        text: Binding<String>,
        keyboard: UIKeyboardType,
        accessibilityLabel: String
    ) -> some View {
        TextField(placeholder, text: text)
            .font(ThemeTokens.monoDigits(.footnote, weight: .regular))
            .foregroundStyle(ThemeTokens.opticalWhite)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(keyboard)
            .textContentType(keyboard == .URL ? .URL : nil)
            .submitLabel(.done)
            .padding(.horizontal, 12)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Palette.hairline, lineWidth: 0.75)
            }
            .disabled(installer.isBusy)
            .accessibilityLabel(accessibilityLabel)
    }

    private func secondaryButtonLabel(icon: String, title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(ThemeTokens.opticalWhite)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
        .background(Palette.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 0.75)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func progressBar(fraction: Double) -> some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                Capsule()
                    .fill(ThemeTokens.tungstenAmber)
                    .frame(width: max(proxy.size.width * clamped, 4))
            }
        }
        .frame(height: 4)
        .accessibilityHidden(true)
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else {
                compactImportPending = false
                return
            }
            importErrorMessage = nil
            if compactImportPending {
                compactImportPending = false
                Task { await installer.importCompactLiveModel(url) }
            } else {
                Task { await installer.importFromFiles(url) }
            }
        case .failure(let error):
            compactImportPending = false
            importErrorMessage = error.localizedDescription
        }
    }
}

extension View {
    /// Quiet grouped Settings card: dark surface + subtle hairline border.
    func settingsCard(
        fill: Color = ModelDownloadSheet.Palette.surface,
        cornerRadius: CGFloat = ModelDownloadSheet.Palette.cornerRadius
    ) -> some View {
        self
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(ModelDownloadSheet.Palette.hairline, lineWidth: 0.75)
            }
    }
}
