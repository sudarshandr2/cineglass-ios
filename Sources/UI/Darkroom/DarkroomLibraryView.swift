import PhotosUI
import SwiftUI

/// Darkroom library: shown as the empty state when no session is open and inside the "Recent
/// Sessions" sheet from the canvas. Lists saved CineGlass sessions for non-destructive re-editing
/// and offers `PhotosPicker` import of any ProRAW DNG / HEIF / JPEG from the Photos library.
struct DarkroomLibraryView: View {
    let darkroom: DarkroomState
    @Binding var selectedPhotoItem: PhotosPickerItem?
    let onSelect: (UUID) -> Void
    let onClose: (() -> Void)?
    let title: String

    init(
        darkroom: DarkroomState,
        selectedPhotoItem: Binding<PhotosPickerItem?>,
        onSelect: @escaping (UUID) -> Void,
        onClose: (() -> Void)? = nil,
        title: String = "Darkroom"
    ) {
        self.darkroom = darkroom
        self._selectedPhotoItem = selectedPhotoItem
        self.onSelect = onSelect
        self.onClose = onClose
        self.title = title
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.lg) {
                header
                importCard
                banners
                sessionsSection
            }
            .padding(.horizontal, ThemeTokens.Spacing.lg)
            .padding(.top, ThemeTokens.Spacing.xs)
            .padding(.bottom, ThemeTokens.Spacing.xxl)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: ThemeTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .accessibilityAddTraits(.isHeader)
                Text("Pick any saved capture or imported photo, then swap lenses, move the focus plane, and re-grade through Optical 23 + Film V2 without touching the original.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let onClose {
                Button("Done", action: onClose)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .frame(minWidth: 52, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .accessibilityLabel("Close recent sessions")
            }
        }
    }

    // MARK: - Import

    private var importCard: some View {
        // Read MainActor state before the PhotosPicker label closure (which is nonisolated).
        let isImporting = darkroom.isImportingPhoto
        let isBusy = darkroom.isImportingPhoto || darkroom.isOpeningSession
        return VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                HStack(spacing: 8) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.small)
                            .tint(ThemeTokens.obsidian)
                    } else {
                        Image(systemName: "photo.on.rectangle")
                            .font(.footnote.weight(.semibold))
                    }
                    Text(isImporting ? "IMPORTING PHOTO…" : "IMPORT FROM PHOTOS")
                        .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(ThemeTokens.obsidian)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(ThemeTokens.tungstenAmber, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(isBusy)
            .opacity(isImporting ? 0.7 : 1)
            .accessibilityLabel("Import a photo from Photos")
            .accessibilityHint("Choose a ProRAW DNG, HEIF, or JPEG to re-create in the Darkroom")

            Text("Supports ProRAW DNG, HEIF, and JPEG. CineGlass copies the photo into its own session store so the Photos library original is never modified.")
                .font(.caption)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ThemeTokens.Spacing.md)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    // MARK: - Banners

    @ViewBuilder
    private var banners: some View {
        if let error = darkroom.errorMessage ?? darkroom.exportErrorMessage {
            DarkroomBannerView(kind: .error, message: error) {
                darkroom.dismissError()
            }
        }
    }

    // MARK: - Sessions

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: ThemeTokens.Spacing.sm) {
                Text("SAVED SESSIONS")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text(storageSummary)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }

            if darkroom.sessions.isEmpty {
                emptySessionsCard
            } else {
                LazyVStack(spacing: ThemeTokens.Spacing.sm) {
                    ForEach(darkroom.sessions) { session in
                        DarkroomSessionRow(
                            summary: session,
                            lensEngraving: lensEngraving(for: session.record.lensId),
                            stockBadge: stockBadge(for: session.record.filmStockId),
                            onOpen: { onSelect(session.id) },
                            onDelete: { Task { await darkroom.deleteSession(id: session.id) } }
                        )
                    }
                }
            }
        }
    }

    private var emptySessionsCard: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            Image(systemName: "camera.aperture")
                .font(.title.weight(.light))
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .accessibilityHidden(true)
            Text("No Saved Sessions Yet")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
            Text("Captures from the viewfinder appear here automatically with their RAW DNG, cached depth map, and preview. You can also import any photo from the Photos library above.")
                .font(.caption)
                .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.82))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(ThemeTokens.Spacing.lg)
        .frame(maxWidth: .infinity)
        .background(
            Color.white.opacity(0.06),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
    }

    private var storageSummary: String {
        let size = darkroom.totalSessionBytes.formatted(.byteCount(style: .file))
        return "\(darkroom.sessions.count) OF \(DarkroomSessionStore.defaultMaxSessions) · \(size)"
    }

    private func lensEngraving(for lensId: String) -> String {
        darkroom.lenses.first(where: { $0.id == lensId })?.engravingLabel ?? lensId
    }

    private func stockBadge(for stockId: String) -> String {
        darkroom.filmStocks.first(where: { $0.id == stockId })?.shortBadge ?? stockId
    }
}
