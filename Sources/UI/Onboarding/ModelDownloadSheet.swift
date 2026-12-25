import SwiftUI
import UniformTypeIdentifiers

/// Stage 7 Model Installer sheet for Apple's `apple/DepthPro2-coreml` package
/// (`depthpro2-s_w4.mlpackage`, 51 MB, research license `apple-amlr`).
///
/// Shows the live `ModelAssetState` (`Not Installed · Using AVDepthData Fallback` /
/// `Downloading %` / `Verifying SHA-256` / `Compiling CoreML` / `Depth Pro 2 Ready`), lets the
/// user edit the archive URL and optional SHA-256 digest, download + verify + compile, import a
/// `.zip` / `.mlpackage` from Files (AirDrop / iCloud Drive / On My iPhone), or remove the model
/// to reclaim storage.
struct ModelDownloadSheet: View {
    @Bindable var installer: ModelInstallerModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showsFileImporter = false
    @State private var showsRemoveConfirmation = false
    @State private var importErrorMessage: String?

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
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: ThemeTokens.Spacing.lg) {
                    statusCard
                    messageBanners
                    downloadCard
                    filesCard
                    removeCard
                    licenseFootnote
                }
                .padding(ThemeTokens.Spacing.lg)
            }
            .scrollIndicators(.hidden)
            .background(ThemeTokens.obsidian.ignoresSafeArea())
            .navigationTitle("Depth Pro 2 Model")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ThemeTokens.tungstenAmber)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Close model installer")
                }
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .task {
            await installer.start()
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
            Text("Frees about 51 MB. CineGlass falls back to AVDepthData or a smooth metric plane until you reinstall.")
        }
    }

    // MARK: - Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                Image(systemName: statusSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text(installer.statusTitle)
                    .font(.headline)
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let fraction = installer.progressFraction {
                ProgressView(value: fraction)
                    .tint(ThemeTokens.tungstenAmber)
                    .accessibilityLabel("Model install progress")
                    .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
            }
            Text(installer.statusDetail)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ThemeTokens.obsidianElevated,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(statusTint.opacity(0.35), lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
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

    // MARK: - URL download

    private var downloadCard: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("DOWNLOAD FROM URL")
            Text("Point CineGlass at a depthpro2-s_w4.mlpackage.zip archive (GitHub Release asset or your own mirror). The archive is unzipped and compiled on device with MLModel.compileModel.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            fieldLabel("Archive URL (.zip)")
            TextField("https://…/depthpro2-s_w4.mlpackage.zip", text: $installer.downloadURLString)
                .font(ThemeTokens.monoDigits(.footnote, weight: .regular))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .textContentType(.URL)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .background(
                    ThemeTokens.obsidianElevated,
                    in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                        .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
                }
                .disabled(installer.isBusy)
                .accessibilityLabel("Model archive URL")
            fieldLabel("SHA-256 (optional)")
            TextField("Leave empty to skip verification", text: $installer.sha256Hex)
                .font(ThemeTokens.monoDigits(.footnote, weight: .regular))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.asciiCapable)
                .submitLabel(.done)
                .padding(.horizontal, 12)
                .frame(minHeight: 46)
                .background(
                    ThemeTokens.obsidianElevated,
                    in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: ThemeTokens.Radius.chip, style: .continuous)
                        .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
                }
                .disabled(installer.isBusy)
                .accessibilityLabel("Expected SHA-256 digest, optional")
            Text("64 hexadecimal characters. When set, the downloaded archive is verified before compiling and a mismatch aborts the install.")
                .font(.caption)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            DarkroomActionButton(
                title: installer.isBusy ? installer.statusTitle.uppercased() : "DOWNLOAD & INSTALL",
                systemImage: "arrow.down.circle",
                emphasis: .primary,
                isEnabled: !installer.isBusy && !trimmedURL.isEmpty
            ) {
                Task { await installer.download() }
            }
            .padding(.top, 2)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ThemeTokens.obsidianElevated.opacity(0.65),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    // MARK: - Local Files import

    private var filesCard: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("IMPORT FROM FILES")
            Text("AirDrop or save depthpro2-s_w4.mlpackage.zip (or the unzipped .mlpackage bundle) to Files / iCloud Drive / On My iPhone, then import it here. CineGlass copies, compiles, and installs it offline.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            DarkroomActionButton(
                title: "IMPORT .ZIP / .MLPACKAGE",
                systemImage: "folder.badge.plus",
                emphasis: .secondary,
                isEnabled: !installer.isBusy
            ) {
                showsFileImporter = true
            }
            .padding(.top, 2)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ThemeTokens.obsidianElevated.opacity(0.65),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    // MARK: - Remove

    private var removeCard: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            sectionTitle("STORAGE")
            Text(installer.isReady
                ? "The compiled model lives in Application Support/Models/DepthPro2 and is used for every Darkroom depth pass."
                : "No compiled Depth Pro 2 model is installed on this device.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            DarkroomActionButton(
                title: "REMOVE MODEL",
                systemImage: "trash",
                emphasis: .destructive,
                isEnabled: installer.isReady && !installer.isBusy
            ) {
                showsRemoveConfirmation = true
            }
            .padding(.top, 2)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            ThemeTokens.obsidianElevated.opacity(0.65),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    private var licenseFootnote: some View {
        Text("Depth Pro 2 weights are published by Apple under the Apple Machine Learning Research Model License (apple-amlr) for non-commercial research use. CineGlass never bundles or downloads the weights automatically; you choose when and from where to install them.")
            .font(.caption2)
            .foregroundStyle(ThemeTokens.secondaryInk)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Helpers

    private var trimmedURL: String {
        installer.downloadURLString.trimmingCharacters(in: .whitespacesAndNewlines)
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
        case .notInstalled: ThemeTokens.secondaryInk
        case .downloading, .verifying, .compiling: ThemeTokens.tungstenAmber
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption, weight: .bold))
            .foregroundStyle(ThemeTokens.tungstenAmber)
            .accessibilityAddTraits(.isHeader)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(ThemeTokens.secondaryInk)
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
