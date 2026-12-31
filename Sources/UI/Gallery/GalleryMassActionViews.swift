import Observation
import SwiftUI
import UIKit

/// MainActor progress bridge between `BatchRenderCoordinator` and the Gallery view.
@MainActor
@Observable
final class GalleryBatchProgressModel {
    var progress: BatchRenderProgress?
    var title = "Exporting"
    var isRunning = false
    private(set) var generation = 0

    @discardableResult
    func begin(title: String, total: Int) -> Int {
        generation += 1
        self.title = title
        progress = BatchRenderProgress(completed: 0, total: total, failedCount: 0)
        isRunning = true
        return generation
    }

    func update(_ progress: BatchRenderProgress, generation: Int) {
        guard generation == self.generation else { return }
        self.progress = progress
    }

    func reset() {
        progress = nil
        isRunning = false
    }
}

/// Matte `chassis` Mass Action Bar shown only in Grid Multi-Select mode (all 44 pt targets).
struct GalleryMassActionBar: View {
    let selectedCount: Int
    let isBusy: Bool
    let onBest: () -> Void
    let onBatchEdit: () -> Void
    let onExport: () -> Void
    let onShare: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.xs) {
            actionButton("BEST", label: "Smart Pick best frames", isEnabled: !isBusy, action: onBest)
            actionButton("BATCH", label: "Batch edit selected photos", isEnabled: !isBusy && selectedCount > 0, action: onBatchEdit)
            actionButton("EXPORT", label: "Export selected photos to Photos", isEnabled: !isBusy && selectedCount > 0, action: onExport)
            actionButton("SHARE", label: "Share selected photos", isEnabled: !isBusy && selectedCount > 0, action: onShare)
            actionButton("DELETE", label: "Delete selected photos", isEnabled: !isBusy && selectedCount > 0, action: onDelete)
        }
        .padding(.horizontal, ThemeTokens.Spacing.sm)
        .padding(.vertical, ThemeTokens.Spacing.xs)
        .frame(maxWidth: .infinity)
        .background(ThemeTokens.chassis)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ThemeTokens.tactileHairline)
                .frame(height: 1)
                .accessibilityHidden(true)
        }
    }

    private func actionButton(
        _ title: String,
        label: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(isEnabled ? ThemeTokens.boneWhite : ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(
                    cornerRadius: ThemeTokens.Radius.key,
                    fill: ThemeTokens.tactileKey,
                    isActive: false,
                    showsHairline: true
                )
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityLabel(label)
    }
}

/// Compact Rams Batch Edit sheet: paste the copied look or pick a quick film stock / preset, with
/// selective Film / Lens / Tone categories (default Film + Tone ON, Lens opt-in).
struct GalleryBatchEditSheet: View {
    enum Source: Equatable {
        case clipboard
        case film(String)
        case preset(String)
    }

    let selectedCount: Int
    let filmCatalog: [FilmStockProfile]
    let presets: [PresetsPanel.SignatureLook]
    let onApply: (CopiedLook, CopiedLookCategories) -> Void
    let onCancel: () -> Void

    @State private var source: Source = .clipboard
    @State private var categories: CopiedLookCategories = .defaultBatch

    private var clipboardLook: CopiedLook? {
        CopiedLookClipboard.shared.paste()
    }

    private var resolvedLook: CopiedLook? {
        switch source {
        case .clipboard:
            return clipboardLook
        case .film(let id):
            return CopiedLook(
                filmStockId: id,
                filmSettings: CopiedLookFilmSettings(FilmLabSettings()),
                lensProfileId: CameraNoneSelection.id,
                aperture: 2.8,
                aspect: .native,
                toneSettings: CopiedLookToneSettings(FilmLabSettings())
            )
        case .preset(let id):
            guard let preset = presets.first(where: { $0.id == id }) else { return nil }
            return CopiedLook(
                filmStockId: preset.stockId,
                filmSettings: CopiedLookFilmSettings(FilmLabSettings()),
                lensProfileId: preset.lensId,
                aperture: preset.aperture ?? 2.8,
                aspect: .native,
                toneSettings: CopiedLookToneSettings(FilmLabSettings())
            )
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.md) {
                HStack {
                    Text("BATCH EDIT")
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("Cancel", action: onCancel)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .frame(minWidth: 64, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .buttonStyle(CineGlassPressStyle())
            }

            Text("\(selectedCount) selected")
                .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                .foregroundStyle(ThemeTokens.graphite)

            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
                Text("LOOK SOURCE")
                    .font(.system(.caption2, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(ThemeTokens.graphite)
                if clipboardLook != nil {
                    sourceRow(title: "Paste Copied Look", isSelected: source == .clipboard) {
                        source = .clipboard
                    }
                }
                Menu {
                    ForEach(filmCatalog) { stock in
                        Button(stock.displayName) { source = .film(stock.id) }
                    }
                } label: {
                    menuRow(title: "Quick Film Stock", value: filmSourceTitle)
                }
                .accessibilityLabel("Quick film stock")
                .accessibilityValue(filmSourceTitle)
                Menu {
                    ForEach(presets) { preset in
                        Button(preset.name) { source = .preset(preset.id) }
                    }
                } label: {
                    menuRow(title: "Quick Preset", value: presetSourceTitle)
                }
                .accessibilityLabel("Quick preset")
                .accessibilityValue(presetSourceTitle)
            }

            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
                Text("APPLY CATEGORIES")
                    .font(.system(.caption2, weight: .semibold))
                    .tracking(0.7)
                    .foregroundStyle(ThemeTokens.graphite)
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    categoryPill("FILM", category: .film)
                    categoryPill("LENS", category: .lens)
                    categoryPill("TONE", category: .tone)
                }
            }

            Button {
                guard let look = resolvedLook else { return }
                onApply(look, categories)
            } label: {
                Text("Apply to \(selectedCount) Selected")
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(resolvedLook == nil || categories.isEmpty ? ThemeTokens.graphite : ThemeTokens.chassis)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .background(
                        resolvedLook == nil || categories.isEmpty ? ThemeTokens.tactileKey : ThemeTokens.signalAmber,
                        in: Capsule()
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(CineGlassPressStyle())
            .disabled(resolvedLook == nil || categories.isEmpty)
            .accessibilityLabel("Apply look to selected photos")
            }
            .padding(ThemeTokens.Spacing.lg)
            .frame(maxWidth: 420, alignment: .topLeading)
        }
        .background(ThemeTokens.recessedWell, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
        .preferredColorScheme(.dark)
    }

    private var filmSourceTitle: String {
        if case .film(let id) = source {
            return filmCatalog.first(where: { $0.id == id })?.displayName ?? id
        }
        return "Choose film stock"
    }

    private var presetSourceTitle: String {
        if case .preset(let id) = source {
            return presets.first(where: { $0.id == id })?.name ?? id
        }
        return "Choose preset"
    }

    private func sourceRow(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(.footnote, weight: .semibold))
                    .foregroundStyle(isSelected ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(ThemeTokens.signalAmber)
                }
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey, isActive: isSelected)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
    }

    private func menuRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
            Spacer(minLength: 8)
            Text(value)
                .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                .foregroundStyle(ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(ThemeTokens.graphite)
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
        .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey)
        .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
    }

    private func categoryPill(_ title: String, category: CopiedLookCategories) -> some View {
        let isOn = categories.contains(category)
        return Button {
            if isOn {
                categories.remove(category)
            } else {
                categories.insert(category)
            }
        } label: {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(isOn ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey, isActive: isOn)
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Apply \(title.lowercased()) category")
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

/// Compact Smart Pick result strip; never auto-deletes — the user explicitly picks keepers or
/// the rest before any destructive action.
struct GallerySmartCullStrip: View {
    let topPicksCount: Int
    let isScoring: Bool
    let onSelectKeepers: () -> Void
    let onSelectRest: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text(isScoring ? "SCORING…" : "Top Picks: \(topPicksCount)")
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.signalAmber)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button("Close", action: onCancel)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .frame(minWidth: 56, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .buttonStyle(CineGlassPressStyle())
            }
            if !isScoring {
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    stripButton("Select Keepers", action: onSelectKeepers)
                    stripButton("Select Rest to Delete", action: onSelectRest)
                }
            }
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, ThemeTokens.Spacing.xs)
        .frame(maxWidth: .infinity)
        .background(ThemeTokens.recessedWell)
        .overlay(alignment: .top) {
            Rectangle().fill(ThemeTokens.tactileHairline).frame(height: 1).accessibilityHidden(true)
        }
    }

    private func stripButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .ramsTile(cornerRadius: ThemeTokens.Radius.key, fill: ThemeTokens.tactileKey)
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(title)
    }
}

/// Inline non-blocking progress bar for mass export / batch edit (`Exporting 4 / 12…` + Cancel).
struct GalleryMassProgressBar: View {
    let progress: BatchRenderProgress
    let title: String
    let onCancel: () -> Void

    private var fraction: Double {
        guard progress.total > 0 else { return 0 }
        return min(max(Double(progress.completed) / Double(progress.total), 0), 1)
    }

    var body: some View {
        VStack(spacing: ThemeTokens.Spacing.xs) {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                Text("\(title) \(min(progress.completed + 1, progress.total)) / \(progress.total)…")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Spacer(minLength: 4)
                Button("Cancel", action: onCancel)
                    .font(.system(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .frame(minWidth: 64, minHeight: ThemeTokens.Layout.minTouchTarget)
                    .buttonStyle(CineGlassPressStyle())
                    .accessibilityLabel("Cancel \(title.lowercased())")
            }
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .tint(ThemeTokens.signalAmber)
                .accessibilityLabel(title)
                .accessibilityValue("\(progress.completed) of \(progress.total)")
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, ThemeTokens.Spacing.xs)
        .background(ThemeTokens.recessedWell)
        .overlay(alignment: .top) {
            Rectangle().fill(ThemeTokens.tactileHairline).frame(height: 1).accessibilityHidden(true)
        }
    }
}

/// Share sheet wrapper for mass-selected sanitized temp files.
struct GalleryMassActivityView: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
