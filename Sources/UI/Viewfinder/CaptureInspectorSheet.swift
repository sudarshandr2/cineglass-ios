import SwiftUI
import UIKit

/// Stage 2 Capture Inspector sheet: preview of the last captured frame, DNG / HEIF / Depth byte
/// sizes, and EXIF telemetry. Placeholder entry point for the Stage 7 Darkroom editor.
struct CaptureInspectorSheet: View {
    let summary: CaptureSummary?
    let thumbnailData: Data?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var previewImage: UIImage?
    @State private var isLoadingPreview = false

    var body: some View {
        NavigationStack {
            Group {
                if let summary {
                    inspectorContent(for: summary)
                } else {
                    emptyState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(ThemeTokens.obsidian.ignoresSafeArea())
            .navigationTitle("Capture Inspector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: summary?.timestamp) {
            await loadPreview()
        }
    }

    // MARK: - Empty state

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Captures Yet", systemImage: "camera.aperture")
        } description: {
            Text("Press the shutter to capture a RAW DNG, HEIF preview, and native depth data.")
        }
        .foregroundStyle(ThemeTokens.opticalWhite)
    }

    // MARK: - Populated state

    private func inspectorContent(for summary: CaptureSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.lg) {
                previewCard

                if summary.hasFilmV2Render {
                    filmV2Card(for: summary)
                }

                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: ThemeTokens.Spacing.sm) {
                        fileTiles(for: summary)
                    }
                } else {
                    HStack(spacing: ThemeTokens.Spacing.sm) {
                        fileTiles(for: summary)
                    }
                }

                telemetryCard(for: summary)

                darkroomFooter
            }
            .padding(ThemeTokens.Spacing.lg)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func fileTiles(for summary: CaptureSummary) -> some View {
        InspectorFileTile(
            title: "DNG",
            systemImage: "photo",
            value: byteText(summary.rawByteCount, isAvailable: summary.hasRaw),
            isAvailable: summary.hasRaw
        )
        InspectorFileTile(
            title: "HEIF",
            systemImage: "photo.on.rectangle",
            value: byteText(summary.heifByteCount, isAvailable: summary.heifByteCount > 0),
            isAvailable: summary.heifByteCount > 0
        )
        InspectorFileTile(
            title: "DEPTH",
            systemImage: "cube",
            value: byteText(summary.depthByteCount, isAvailable: summary.hasDepth),
            isAvailable: summary.hasDepth
        )
    }

    private var previewCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .fill(ThemeTokens.obsidianElevated)

            if let previewImage {
                Image(uiImage: previewImage)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: ThemeTokens.Radius.card))
            } else if isLoadingPreview {
                ProgressView()
                    .tint(ThemeTokens.opticalWhite)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.title.weight(.light))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                    Text("Preview unavailable · RAW only")
                        .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 180, maxHeight: 320)
        .clipShape(.rect(cornerRadius: ThemeTokens.Radius.card))
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(previewImage == nil ? "Capture preview unavailable" : "Captured frame preview")
    }

    private func telemetryCard(for summary: CaptureSummary) -> some View {
        let lines = telemetryLines(for: summary)
        return VStack(spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                LabeledContent {
                    Text(line.value)
                        .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                        .foregroundStyle(ThemeTokens.opticalWhite)
                        .multilineTextAlignment(.trailing)
                } label: {
                    Text(line.label)
                        .font(.footnote)
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
                .padding(.vertical, 8)
                .accessibilityElement(children: .combine)

                if index < lines.count - 1 {
                    Divider()
                        .overlay { ThemeTokens.opticalWhite.opacity(0.08) }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(ThemeTokens.obsidianElevated, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
    }

    // MARK: - Film V2 telemetry (Stage 4)

    private func filmV2Card(for summary: CaptureSummary) -> some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            filmV2Header(for: summary)

            VStack(spacing: 0) {
                filmV2Row(label: "Film stock", value: summary.filmStockName ?? "—")
                filmV2Divider
                filmV2Row(label: "Print curve", value: printCurveText(for: summary))
                if let lights = summary.printerLightsRGB, lights.count == 3 {
                    filmV2Divider
                    filmV2Row(label: "Printer lights", value: printerLightsText(lights))
                }
                filmV2Divider
                filmV2Row(label: "Film V2 render", value: renderTimeText(for: summary))
            }
        }
        .padding(ThemeTokens.Spacing.md)
        .background(
            ThemeTokens.obsidianElevated,
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func filmV2Header(for summary: CaptureSummary) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
                filmV2Title
                saveStatusBadge(summary.photoSaveStatus)
            }
        } else {
            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                filmV2Title
                Spacer(minLength: ThemeTokens.Spacing.xs)
                saveStatusBadge(summary.photoSaveStatus)
            }
        }
    }

    private var filmV2Title: some View {
        HStack(spacing: 6) {
            Image(systemName: "film.stack")
                .font(.footnote.weight(.semibold))
            Text("FILM V2 · PHYSICAL PRINT")
                .font(ThemeTokens.monoDigits(.caption, weight: .bold))
        }
        .foregroundStyle(ThemeTokens.tungstenAmber)
    }

    private func saveStatusBadge(_ status: CaptureSummary.PhotoSaveStatus) -> some View {
        let tint: Color = status == .saved ? ThemeTokens.tungstenAmber : ThemeTokens.secondaryInk
        return HStack(spacing: 4) {
            if status == .saving {
                ProgressView()
                    .controlSize(.mini)
                    .tint(ThemeTokens.opticalWhite)
            } else {
                Image(systemName: status.systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(status.badgeLabel)
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ThemeTokens.subtleFill, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tint.opacity(status == .saved ? 0.55 : 0.25), lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Photos save status")
        .accessibilityValue(status.accessibleLabel)
    }

    private func filmV2Row(label: String, value: String) -> some View {
        LabeledContent {
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .multilineTextAlignment(.trailing)
        } label: {
            Text(label)
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }

    private var filmV2Divider: some View {
        Divider()
            .overlay { ThemeTokens.opticalWhite.opacity(0.08) }
    }

    private func printCurveText(for summary: CaptureSummary) -> String {
        guard let curve = summary.printCurveLabel else { return "—" }
        if let name = summary.printStockName, !name.isEmpty {
            return "\(curve) · \(name)"
        }
        return curve
    }

    private func printerLightsText(_ lights: [Float]) -> String {
        lights
            .map { "\(Int($0.rounded()))" }
            .joined(separator: " / ")
    }

    private func renderTimeText(for summary: CaptureSummary) -> String {
        guard let milliseconds = summary.renderMilliseconds else { return "—" }
        return "\(Int(milliseconds.rounded())) ms"
    }

    private var darkroomFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "film")
                    .font(.footnote.weight(.semibold))
                Text("DARKROOM EDITOR · STAGE 7")
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
            }
            .foregroundStyle(ThemeTokens.tungstenAmber)

            Text("This capture was graded through the Film V2 physical film pipeline. Lens swapping, retroactive tap-to-focus, and the Darkroom editor arrive in Stage 7. Your capture stays on this device.")
                .font(.footnote)
                .foregroundStyle(ThemeTokens.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, ThemeTokens.Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Formatting

    private func byteText(_ count: Int, isAvailable: Bool) -> String {
        guard isAvailable, count > 0 else { return "—" }
        return Int64(count).formatted(.byteCount(style: .file))
    }

    private func telemetryLines(for summary: CaptureSummary) -> [CaptureTelemetryLine] {
        let focal = summary.focalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        let zoom = summary.hardwareZoomFactor.formatted(.number.precision(.fractionLength(3)).grouping(.never))
        let ev = summary.ev100.formatted(.number.precision(.fractionLength(2)).grouping(.never))
        let whiteBalance = summary.whiteBalanceKelvin.map { ParameterScale.formatKelvin($0) } ?? "Auto"
        return [
            CaptureTelemetryLine(label: "Lens", value: summary.lensEngraving),
            CaptureTelemetryLine(label: "Focal length", value: "\(focal)mm · 35mm equiv."),
            CaptureTelemetryLine(label: "Aperture", value: ParameterScale.formatAperture(summary.aperture)),
            CaptureTelemetryLine(label: "Shutter", value: ParameterScale.formatShutter(seconds: summary.shutterSeconds) + " s"),
            CaptureTelemetryLine(label: "ISO", value: ParameterScale.formatISO(summary.iso)),
            CaptureTelemetryLine(label: "EV100", value: ev),
            CaptureTelemetryLine(label: "White balance", value: whiteBalance),
            CaptureTelemetryLine(label: "Focus", value: focusText(for: summary)),
            CaptureTelemetryLine(label: "Hardware zoom", value: "×\(zoom)"),
            CaptureTelemetryLine(label: "Resolution", value: "\(summary.pixelWidth) × \(summary.pixelHeight)"),
            CaptureTelemetryLine(
                label: "Captured",
                value: summary.timestamp.formatted(.dateTime.month().day().year().hour().minute())
            )
        ]
    }

    private func focusText(for summary: CaptureSummary) -> String {
        let mode = summary.focusMode == .manual ? "Manual" : "Auto"
        guard let distance = summary.focusDistanceMeters else { return mode }
        let text = distance.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return "\(mode) · \(text) m"
    }

    // MARK: - Preview loading

    private func loadPreview() async {
        guard let thumbnailData else {
            previewImage = nil
            return
        }
        isLoadingPreview = true
        defer { isLoadingPreview = false }
        if let jpegData = await ThumbnailDecoder.shared.makeThumbnailJPEGData(
            from: thumbnailData,
            maxPixelSize: 1024
        ), let image = UIImage(data: jpegData) {
            previewImage = image
        } else {
            previewImage = UIImage(data: thumbnailData)
        }
    }
}
