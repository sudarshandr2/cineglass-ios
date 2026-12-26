import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Stage 9B-Fix-2 Model Installer sheet for Apple's `apple/DepthPro2-coreml` packages
/// (`S` / `B` / `L` / `H+` depth tiers + one shared `depthpro2-fov_512x896` head, research
/// license `apple-amlr`).
///
/// Obsidian canvas + floating refractive Liquid Glass cards:
/// * **Primary 1-tap CTA** — installs the selected capacity tier straight from the public Hugging
///   Face Hub tree listing (no archive mirror, zero HTTP 404s).
/// * **Shared FOV head card** — one 91 MB `depthpro2-fov` install reused by every tier.
/// * **Depth Resolution picker** — `Auto (Safe)` plus five explicit presets, 640×360 up to
///   1280×720.
/// * **Secondary glass options** tucked underneath — Import from Files (`.zip` / `.mlpackage` /
///   `.mlmodelc`) and an expandable Custom Mirror URL + optional SHA-256.
/// * Live `ModelAssetState` status card with amber byte progress, error banners, storage removal,
///   and the license footnote.
struct ModelDownloadSheet: View {
    @Bindable var installer: ModelInstallerModel
    @Environment(\.dismiss) private var dismiss
    @State private var showsFileImporter = false
    @State private var showsRemoveConfirmation = false
    @State private var showsCustomMirror = false
    @State private var showsDebugLogs = false
    @State private var importErrorMessage: String?
    @State private var incompleteBreadcrumb: String?

    /// `.zip` archives plus CoreML package / folder types for direct `.mlpackage` / `.mlmodelc` import.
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

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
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
                    diagnosticsCard
                    DepthRuntimeCard(installer: installer)
                    tierSelectorCard
                    VStack(alignment: .leading, spacing: 14) {
                        sharedFOVCard
                        statusCard
                    }
                    messageBanners
                    primaryDownloadButton
                    secondaryOptionsCard
                    storageCard
                    licenseFootnote
                }
                .padding(.horizontal, ThemeTokens.Spacing.lg)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.hidden)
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
        .onChange(of: installer.downloadURLString) { _, _ in
            installer.markFieldsEdited()
            importErrorMessage = nil
        }
        .onChange(of: installer.sha256Hex) { _, _ in
            installer.markFieldsEdited()
            importErrorMessage = nil
        }
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: Self.importContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .confirmationDialog(
            "Remove Depth Pro 2?",
            isPresented: $showsRemoveConfirmation,
            titleVisibility: .visible
        ) {
            Button("Remove Model", role: .destructive) {
                Task { await installer.removeModel() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes every installed Depth Pro 2 package (S / B / L / H+) plus the shared FOV head and frees their storage. CineGlass falls back to AVDepthData or a smooth metric plane until you reinstall.")
        }
        .sheet(isPresented: $showsDebugLogs) {
            DebugLogsSheet()
        }
    }

    // MARK: - Diagnostics (crash breadcrumb context + persistent Debug Logs viewer)

    private var diagnosticsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("DIAGNOSTICS")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityAddTraits(.isHeader)
            Text("Capture, camera, Depth Pro 2 and export events persist to Application Support/CineGlassLogs across the current and previous session.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showsDebugLogs = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Debug Logs")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(ThemeTokens.opticalWhite)
                        Text("Current · Previous · System (OSLog)")
                            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.74))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.7))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(ThemeTokens.obsidianElevated.opacity(0.9), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Debug Logs")
            .accessibilityValue("Opens current, previous and system logs with copy all, share and clear")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas)
    }

    // MARK: - Package tier selector (S / B / L / H+)

    private var tierSelectorCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text("MODEL PACKAGE")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("TARGET \(installer.activeResolutionLabel)")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
            }
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(DepthPro2ModelTier.allCases) { tier in
                    tierButton(tier)
                }
            }
            if let warning = installer.selectedTier.highRAMWarning {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(ThemeTokens.danger)
                        .accessibilityHidden(true)
                    Text(warning)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(ThemeTokens.danger.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ThemeTokens.danger.opacity(0.45), lineWidth: 1)
                }
                .accessibilityElement(children: .combine)
            }
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)
                .accessibilityHidden(true)
            resolutionPicker
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas)
    }

    // MARK: - Shared FOV head (one package reused by every tier)

    private var sharedFOVCard: some View {
        let fov = DepthPro2FOVModel.shared
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("SHARED FOV HEAD")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: installer.isFOVModelInstalled ? "checkmark.circle.fill" : "circle.dashed")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                    Text(installer.isFOVModelInstalled ? "INSTALLED" : "OPTIONAL")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundStyle(installer.isFOVModelInstalled ? ThemeTokens.success : ThemeTokens.opticalWhite.opacity(0.82))
            }
            Text(fov.summary)
                .font(.caption2)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await installer.downloadFOVFromHuggingFace() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(installer.fovDownloadButtonTitle)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                }
                .foregroundStyle(installer.isBusy ? ThemeTokens.opticalWhite.opacity(0.55) : ThemeTokens.tungstenAmber)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(
                    Capsule().fill(ThemeTokens.tungstenAmber.opacity(installer.isBusy ? 0.05 : 0.14))
                )
                .overlay {
                    Capsule().strokeBorder(
                        ThemeTokens.tungstenAmber.opacity(installer.isBusy ? 0.24 : 0.72),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(installer.isBusy)
            .accessibilityLabel(installer.isFOVModelInstalled
                ? "Reinstall shared Depth Pro 2 field of view head"
                : "Download shared Depth Pro 2 field of view head")
            .accessibilityValue(installer.isFOVModelInstalled ? "Installed" : "Not installed")
            .accessibilityHint("Installs one 91 megabyte depthpro2 fov package reused by S, B, L and H+ tiers.")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas, isActive: installer.isFOVModelInstalled)
    }

    // MARK: - Depth Resolution picker (Auto + 5 presets, persisted alongside the active tier)

    private var resolutionPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("DEPTH RESOLUTION · 5 PRESETS")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("PREVIEW \(installer.activeResolutionLabel) · EXPORT \(installer.exportResolutionLabel)")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
            }
            resolutionButton(.auto)
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(DepthPro2ResolutionPreference.presets) { preference in
                    resolutionButton(preference)
                }
            }
            Text("Auto (Safe) keeps S/B at 640×360 preview + 854×480 export and L/H+ at 640×360. The five explicit presets run from 640×360 fast preview to 1280×720 full high-detail; buckets whose estimated resident footprint exceeds 55% of device RAM step down automatically to protect against Jetsam/OOM.")
                .font(.caption2)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.76))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func resolutionButton(_ preference: DepthPro2ResolutionPreference) -> some View {
        let isSelected = installer.selectedResolutionPreference == preference
        return Button {
            Task { await installer.selectResolutionPreference(preference) }
        } label: {
            HStack(spacing: 4) {
                Text(preference.displayName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isBusy)
        .opacity(installer.isBusy ? 0.6 : 1)
        .accessibilityLabel("Depth resolution \(preference.displayName)")
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint("Persists this CoreML resolution function alongside the active package tier.")
    }

    private func tierButton(_ tier: DepthPro2ModelTier) -> some View {
        let isSelected = installer.selectedTier == tier
        let isInstalled = installer.installedTiers.contains(tier)
        let isRecommended = installer.recommendedTier == tier
        let label = tierButtonLabel(
            tier: tier,
            isSelected: isSelected,
            isInstalled: isInstalled,
            isRecommended: isRecommended
        )
        return Button {
            Task { await installer.selectTier(tier) }
        } label: {
            label
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isBusy)
        .opacity(installer.isBusy ? 0.6 : 1.0)
        .accessibilityLabel(tierAccessibilityLabel(tier))
        .accessibilityValue(tierAccessibilityValue(tier, isSelected: isSelected, isInstalled: isInstalled, isRecommended: isRecommended))
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityHint(tierAccessibilityHint(tier))
    }

    private func tierButtonLabel(
        tier: DepthPro2ModelTier,
        isSelected: Bool,
        isInstalled: Bool,
        isRecommended: Bool
    ) -> some View {
        let fill: AnyShapeStyle = isSelected
            ? AnyShapeStyle(ThemeTokens.tungstenAmber)
            : AnyShapeStyle(Color.white.opacity(0.07))
        let border: Color = isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.16)
        let foreground: Color = isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite
        let badgeText: String = isRecommended ? "RECOMMENDED" : tier.displayName
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 3) {
                Text(tier.shortName)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .heavy))
                if isInstalled {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2.weight(.bold))
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            Text(tier.packageSizeLabel)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(badgeText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .opacity(0.86)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
        .background(fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(border, lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func tierAccessibilityLabel(_ tier: DepthPro2ModelTier) -> String {
        "Depth Pro 2 \(tier.displayName), \(tier.packageSizeLabel)"
    }

    private func tierAccessibilityValue(
        _ tier: DepthPro2ModelTier,
        isSelected: Bool,
        isInstalled: Bool,
        isRecommended: Bool
    ) -> String {
        var parts: [String] = []
        parts.append(isSelected ? "Selected" : "Not selected")
        parts.append(isInstalled ? "installed" : "not installed")
        if isRecommended {
            parts.append("recommended for this device")
        }
        return parts.joined(separator: ", ")
    }

    private func tierAccessibilityHint(_ tier: DepthPro2ModelTier) -> String {
        let defaults = DepthPro2TierPolicy.defaultResolutionSummary(tier: tier, preference: installer.selectedResolutionPreference)
        if let warning = tier.highRAMWarning {
            return "\(tier.summary) \(defaults). \(warning)"
        }
        return "\(tier.summary) Runs \(defaults)."
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("DEPTH PRO 2")
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                Text("Model Installer")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.body.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .cineGlassPill(tone: .canvas)
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close model installer")
        }
    }

    // MARK: - Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(statusTint.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: statusSymbol)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(statusTint)
                }
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(installer.statusTitle)
                        .font(.headline)
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(statusCaption)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let fraction = installer.progressFraction {
                progressBar(fraction: fraction)
            }
            Text(installer.statusDetail)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            metaChips
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas, isActive: installer.isReady)
        .accessibilityElement(children: .combine)
    }

    private func progressBar(fraction: Double) -> some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [ThemeTokens.tungstenAmber.opacity(0.85), ThemeTokens.tungstenAmber],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(proxy.size.width * clamped, 6))
                    .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 5)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private var metaChips: some View {
        HStack(spacing: 6) {
            metaChip(installer.selectedTier.packageSizeLabel)
            metaChip("Apple CoreML")
            metaChip(installer.activeResolutionLabel)
            metaChip("CPU+GPU")
        }
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.92))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
            }
    }

    @ViewBuilder
    private var messageBanners: some View {
        if let error = importErrorMessage ?? installer.lastError {
            DarkroomBannerView(kind: .error, message: error) {
                importErrorMessage = nil
                installer.clearMessages()
            }
        } else if let info = installer.infoMessage {
            DarkroomBannerView(kind: .success, message: info)
        }
    }

    // MARK: - Primary 1-tap Hugging Face install

    private var primaryDownloadButton: some View {
        Button {
            Task { await installer.downloadFromHuggingFace() }
        } label: {
            HStack(spacing: 9) {
                if installer.isBusy {
                    ProgressView()
                        .controlSize(.small)
                        .tint(ThemeTokens.obsidian)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.body.weight(.bold))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(installer.primaryButtonTitle)
                        .font(.footnote.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.68)
                    if !installer.isBusy {
                        Text("1-tap · apple/DepthPro2-coreml · \(installer.selectedTier.packageDirectoryName)")
                            .font(.caption2.weight(.medium))
                            .opacity(0.80)
                            .lineLimit(1)
                            .minimumScaleFactor(0.66)
                    }
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(ThemeTokens.obsidian)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 58)
            .background(
                LinearGradient(
                    colors: [
                        ThemeTokens.tungstenAmber,
                        Color(red: 0.92, green: 0.60, blue: 0.11)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 1)
            }
            .shadow(color: ThemeTokens.tungstenAmber.opacity(0.32), radius: 12, y: 5)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(installer.isBusy)
        .opacity(installer.isBusy ? 0.82 : 1)
        .accessibilityLabel(installer.primaryButtonTitle)
        .accessibilityHint("Downloads \(installer.selectedTier.packageDirectoryName) from Hugging Face, verifies every file, and compiles it for CoreML on the CPU+GPU backend.")
    }

    // MARK: - Secondary options (Files import + custom mirror)

    private var secondaryOptionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("OTHER INSTALL OPTIONS")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityAddTraits(.isHeader)

            Button {
                showsFileImporter = true
            } label: {
                optionRow(
                    icon: "folder.badge.plus",
                    title: "Import from Files",
                    detail: "Offline .zip, .mlpackage, or .mlmodelc"
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(installer.isBusy)
            .opacity(installer.isBusy ? 0.5 : 1)
            .accessibilityLabel("Import from Files")
            .accessibilityHint("Choose a zipped or unzipped Depth Pro 2 package to compile offline.")

            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 1)
                .accessibilityHidden(true)

            Button {
                withAnimation(.easeOut(duration: 0.22)) {
                    showsCustomMirror.toggle()
                }
            } label: {
                optionRow(
                    icon: "link",
                    title: "Custom Mirror URL",
                    detail: trimmedURL.isEmpty ? "Optional .zip archive or self-hosted mirror" : trimmedURL,
                    showsDisclosure: true
                )
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Custom Mirror URL")
            .accessibilityValue(showsCustomMirror ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows the optional archive URL and SHA-256 fields.")

            if showsCustomMirror {
                customMirrorFields
                    .transition(.opacity)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas)
    }

    private func optionRow(
        icon: String,
        title: String,
        detail: String,
        showsDisclosure: Bool = false
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .frame(width: 30, height: 30)
                .background(ThemeTokens.tungstenAmber.opacity(0.14), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.78))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if showsDisclosure {
                Image(systemName: showsCustomMirror ? "chevron.up" : "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var customMirrorFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            fieldLabel("Archive URL (.zip → \(installer.selectedTier.archiveFileName))")
            glassTextField(
                placeholder: "https://…/\(installer.selectedTier.archiveFileName)",
                text: $installer.downloadURLString,
                keyboard: .URL,
                accessibilityLabel: "Model archive URL"
            )
            fieldLabel("SHA-256 (optional)")
            glassTextField(
                placeholder: "64 hex characters · empty skips verification",
                text: $installer.sha256Hex,
                keyboard: .asciiCapable,
                accessibilityLabel: "Expected SHA-256 digest, optional"
            )
            Text("Used only for mirror installs. The 1-tap Hugging Face installer verifies Git LFS SHA-256 digests automatically.")
                .font(.caption2)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.76))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await installer.download() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.footnote.weight(.semibold))
                    Text("DOWNLOAD FROM MIRROR")
                        .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(canUseMirror ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(
                    Capsule().fill(ThemeTokens.tungstenAmber.opacity(canUseMirror ? 0.14 : 0.05))
                )
                .overlay {
                    Capsule().strokeBorder(
                        ThemeTokens.tungstenAmber.opacity(canUseMirror ? 0.80 : 0.22),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!canUseMirror)
            .accessibilityLabel("Download and install from custom mirror")
        }
        .padding(.top, 2)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
    }

    private func glassTextField(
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
            .frame(minHeight: 46)
            .background(
                Color.black.opacity(0.42),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            }
            .disabled(installer.isBusy)
            .accessibilityLabel(accessibilityLabel)
    }

    // MARK: - Storage

    private var storageCard: some View {
        let canRemove = installer.isReady && !installer.isBusy
        return VStack(alignment: .leading, spacing: 10) {
            Text("STORAGE")
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityAddTraits(.isHeader)
            Text(installer.isReady
                ? "The compiled model lives in Application Support/Models/DepthPro2 and powers every Darkroom depth pass."
                : "No compiled Depth Pro 2 model is installed. CineGlass keeps working with AVDepthData or the smooth metric-plane fallback.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                .fixedSize(horizontal: false, vertical: true)
            Button {
                showsRemoveConfirmation = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                        .font(.footnote.weight(.semibold))
                    Text("Remove Model")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                }
                .foregroundStyle(canRemove ? ThemeTokens.opticalWhite : ThemeTokens.opticalWhite.opacity(0.5))
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(ThemeTokens.cinemaCrimson.opacity(canRemove ? 0.28 : 0.08), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ThemeTokens.cinemaCrimson.opacity(canRemove ? 0.78 : 0.24),
                        lineWidth: 1
                    )
                }
                .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(!canRemove)
            .accessibilityLabel("Remove installed Depth Pro 2 model")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassCard(cornerRadius: 24, tone: .canvas)
    }

    private var licenseFootnote: some View {
        Text("Depth Pro 2 weights are published by Apple under the Apple Machine Learning Research Model License (apple-amlr) for non-commercial research use. CineGlass never bundles model weights; you choose when to install them.")
            .font(.caption2)
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.68))
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Helpers

    private var trimmedURL: String {
        installer.downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canUseMirror: Bool {
        !installer.isBusy && !trimmedURL.isEmpty
    }

    private var statusSymbol: String {
        switch installer.assetState {
        case .notInstalled: "cpu"
        case .downloading: "arrow.down.circle"
        case .verifying: "checkmark.shield"
        case .compiling: "gearshape.2"
        case .ready: "checkmark.seal.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var statusTint: Color {
        switch installer.assetState {
        case .ready: ThemeTokens.tungstenAmber
        case .failed: ThemeTokens.danger
        case .notInstalled: ThemeTokens.opticalWhite.opacity(0.82)
        case .downloading, .verifying, .compiling: ThemeTokens.tungstenAmber
        }
    }

    private var statusCaption: String {
        switch installer.assetState {
        case .notInstalled: "OPTIONAL · FALLBACK ACTIVE"
        case .downloading: "HUGGING FACE · BYTE PROGRESS"
        case .verifying: "VERIFYING PACKAGE FILES"
        case .compiling: "COMPILING COREML"
        case .ready: "READY FOR DARKROOM DEPTH"
        case .failed: "INSTALL FAILED"
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            importErrorMessage = nil
            Task { await installer.importFromFiles(url) }
        case .failure(let error):
            importErrorMessage = error.localizedDescription
        }
    }
}
